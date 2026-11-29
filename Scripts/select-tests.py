#!/usr/bin/env python3
"""Chooses what CI runs for a set of changed files (test impact selection).

    Scripts/select-tests.py --base <commit>         # files changed since <commit>
    Scripts/select-tests.py --files a.swift b.swift # these files
    Scripts/select-tests.py --all                   # everything, as main runs
    Scripts/select-tests.py --check                 # the mapping is complete
    Scripts/select-tests.py --explain <file>        # what one file selects, and why
    Scripts/select-tests.py --merge-timings out.json selftest-*.json

It prints one JSON object:

    {"code": true, "samples": false, "sanitize": true, "apps": false,
     "groups": [...] or "all", "shards": [{"index": 1, "groups": "a,b"}, ...],
     "seconds": 120, "reasons": {path: why}}

- `code`: anything but documentation changed; without it CI skips the
  macOS jobs, and `samples` says whether the documentation's Swift samples
  changed (with `--base`, the ```swift blocks themselves, not the prose
  around them), so that they need compiling.
- `sanitize`: the library or its tests changed: run them under the
  sanitizers.
- `groups`: the SelfTest groups to run; `Scripts/test-impact.json`'s
  `smoke` groups run with any code change. `shards` splits them between
  runners by duration (`--timings`, by default
  Scripts/selftest-timings.json; CI passes the last main run's), longest
  first, each to the runner with the least so far, on as many runners
  as keep each near SHARD_SECONDS, up to MAX_SHARDS. The runners start
  from one build (CI's `bundle` job), so another runner costs its start,
  not a build.
- `apps`: run the Gallery smoke test and the footprint measurement (main,
  or a change to those examples); they count towards shard 1, whose
  entry says `"apps": true`.

How a changed file selects SelfTest groups, first rule that applies:

1. `everything` globs (the C bridge, the helpers, the manifests, the
   harness, the bundler, these scripts and CI itself): every group.
2. `noSelfTest` globs (unit tests, scripts with checks of their own, the
   other examples): the smoke groups only.
3. A group's own globs in `groups`: that group.
4. A check file of SelfTest: the groups whose check function it declares
   (`SelfTest.checkGroups`), unless something it declares is used by
   another SelfTest file, which makes it shared: every group.
5. A library source file: every group when it declares a type that more
   than CORE_TYPE_SHARE of the groups use (CefPage, CefRuntime, a view);
   otherwise the groups whose checks, or the SelfTest helpers they call,
   mention a public name it declares (types, and member names that are
   compound or long: `text` or `url` tell nothing). A file with no such
   name, or none any group mentions, selects every group.
6. Anything else that is not documentation: every group.

So a mapping that is missing costs time, never coverage of what it cannot
see; what it can miss is a group that reaches a file only through another
file's API, which the run on main, which runs every group, then catches.
`--check`, which CI runs, fails when a group of `checkGroups` has no entry
in `groups`, an entry names no group, or a glob matches no file, so that
the mapping cannot rot silently.
"""

import argparse
import fnmatch
import json
import math
import re
import subprocess
import sys
from functools import lru_cache
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CONFIG = ROOT / "Scripts" / "test-impact.json"
SELFTEST = ROOT / "Examples" / "Sources" / "SelfTest"

# Documentation: changes here need no macOS job; the documents
# Scripts/check-doc-samples.py reads hold Swift samples that compile.
DOC_GLOBS = ["*.md", "docs/*", "www/*", "LICENSE", ".spi.yml", ".github/ISSUE_TEMPLATE/*"]
SAMPLE_GLOBS = ["README.md", "docs/*.md", "www/pages/*.md", "skills/*.md"]
# Under these a .md or an image can be a resource, so it is code.
TARGET_GLOBS = ["Sources/*", "Tests/*", "Examples/Sources/*", "Examples/Tests/*", "Plugins/*"]
# Changes that make the Gallery and footprint checks worth running on a
# pull request; main always runs them.
APP_GLOBS = ["Examples/Sources/Gallery/*", "Examples/Sources/Minimal/*", "Examples/Sources/Browser/*"]
# Changes that the sanitizers' runs of the unit tests cover.
SANITIZE_GLOBS = ["Sources/*", "Tests/*", "Package.swift", "CEF_VERSION.json", ".github/workflows/*"]
TIMINGS = ROOT / "Scripts" / "selftest-timings.json"
# Seconds of groups each runner aims at, and the most runners: with unit
# still running when they start, four keep a run within the five macOS
# jobs a free account runs at a time.
SHARD_SECONDS = 150
MAX_SHARDS = 4
# What a group costs beyond its own time (a process and Chromium start).
GROUP_OVERHEAD_SECONDS = 1.0
# The Gallery smoke test and the footprint, on shard 1 (29 + 56 s on main,
# November 2026); the `bundle` job bundles the apps.
APPS_SECONDS = 90
DEFAULT_GROUP_SECONDS = 3.0

DECLARATION = re.compile(
    r"^\s*(?:@[\w()., ]+\s+)*((?:public|open|internal|private|fileprivate|static|final|nonisolated|"
    r"override|mutating|@MainActor|package)\s+)*"
    r"(?:func|var|let|case|struct|class|enum|protocol|typealias|actor)\s+([A-Za-z_]\w*)", re.M)
PUBLIC = re.compile(r"\b(public|open)\b")
GROUP_ENTRY = re.compile(r'^\s*\("(\w[\w-]*)",\s*\{?\s*(\w+)', re.M)
# A file that declares a type more groups than this share mention is core.
CORE_TYPE_SHARE = 0.15
TYPE_DECLARATION = re.compile(
    r"^(?:public |open |final |@\w+ )*(?:struct|class|enum|protocol|actor)\s+([A-Z]\w*)", re.M)
IGNORED_NAMES = {"init", "body", "description", "rawValue", "none", "shared", "default", "value", "make",
                 "id", "run", "self", "Self"}


def matches(path: str, globs) -> bool:
    return any(fnmatch.fnmatchcase(path, glob) for glob in globs)


def load_config() -> dict:
    return json.loads(CONFIG.read_text())


@lru_cache(maxsize=None)
def tracked_files() -> tuple:
    out = subprocess.run(["git", "-C", str(ROOT), "ls-files"], check=True, capture_output=True, text=True).stdout
    return tuple(line for line in out.splitlines() if line)


@lru_cache(maxsize=None)
def text(path: str) -> str:
    try:
        return (ROOT / path).read_text(errors="replace")
    except OSError:
        return ""


def check_groups() -> list:
    """(group, check function) in `SelfTest.checkGroups` order."""
    source = text("Examples/Sources/SelfTest/SelfTest/SelfTest.swift")
    start = source.index("static let checkGroups")
    end = source.index("]\n", start)
    return GROUP_ENTRY.findall(source[start:end])


def declared(path: str, public_only: bool) -> set:
    names = set()
    for match in DECLARATION.finditer(text(path)):
        line = match.group(0).lstrip("\n")
        # Locals (deeper than a type's members) are not seen elsewhere.
        if len(line) - len(line.lstrip(" ")) > 4:
            continue
        if public_only and not PUBLIC.search(line):
            continue
        name = match.group(2)
        if len(name) >= 3 and name not in IGNORED_NAMES:
            names.add(name)
    return names


@lru_cache(maxsize=None)
def words(path: str) -> frozenset:
    return frozenset(re.findall(r"[A-Za-z_]\w*", text(path)))


def declared_types(path: str) -> set:
    """The types `path` declares at its top level (not those it extends)."""
    return set(TYPE_DECLARATION.findall(text(path)))


def mentions(path: str, names: set) -> bool:
    return not words(path).isdisjoint(names)


@lru_cache(maxsize=None)
def selftest_files() -> tuple:
    return tuple(p for p in tracked_files() if p.startswith("Examples/Sources/SelfTest/") and p.endswith(".swift"))


@lru_cache(maxsize=None)
def group_files() -> dict:
    """Each group's check files: where its check function is declared, and
    the SelfTest files its `groups` globs name."""
    config = load_config()
    files = {}
    for group, function in check_groups():
        own = [p for p in selftest_files() if re.search(rf"\bfunc {function}\(", text(p))]
        extra = [p for p in selftest_files() if matches(p, config["groups"].get(group, []))]
        files[group] = sorted(set(own + extra))
    return files


def selftest_file_groups(path: str):
    """The groups a SelfTest file selects, or None for every group."""
    owners = {g for g, files in group_files().items() if path in files}
    if not owners:
        return None
    names = declared(path, public_only=False)
    functions = dict(check_groups())
    names -= {functions[g] for g in owners}
    own_files = {p for g in owners for p in group_files()[g]}
    for other in selftest_files():
        if other not in own_files and mentions(other, names):
            return None
    return owners


HELPER = re.compile(r"^ {0,4}(?:@\w+ )*(?:public |package |private |fileprivate |static |nonisolated )*func (\w+)", re.M)
# Where a declaration at a type's top level, or the type itself, ends.
BOUNDARY = re.compile(r"^ {0,4}(?:\S)", re.M)


@lru_cache(maxsize=None)
def helper_words() -> dict:
    """The words of each function SelfTest's files declare at a type's top
    level, by name: what a group reaches through a helper such as
    hostOffscreen(_:) counts as what it mentions."""
    helpers = {}
    for path in selftest_files():
        source = text(path)
        boundaries = [m.start() for m in BOUNDARY.finditer(source)] + [len(source)]
        for match in HELPER.finditer(source):
            end = next(b for b in boundaries if b > match.start())
            body = set(re.findall(r"[A-Za-z_]\w*", source[match.start():end]))
            helpers[match.group(1)] = helpers.get(match.group(1), set()) | body
    return helpers


@lru_cache(maxsize=None)
def group_words() -> dict:
    """Each group's words, with those of the helpers it calls (one call
    deep; not other groups' check functions)."""
    result = {}
    checks = {function for _, function in check_groups()}
    helpers = {name: body for name, body in helper_words().items() if name not in checks}
    for group, files in group_files().items():
        found = set().union(*(words(p) for p in files))
        for name in found & helpers.keys():
            found = found | helpers[name]
        result[group] = frozenset(found)
    return result


def distinctive(names: set) -> set:
    """The names that say which groups use a file: types and compound or
    long member names. A short plain word such as `text` or `url` is a
    member of many types, and a check that mentions it need not use this
    file's. Leaving a name out never drops a group that mentions another
    of the file's names; a file left with no names selects every group."""
    return {n for n in names if n[0].isupper() or any(c.isupper() for c in n) or len(n) >= 7}


def library_file_groups(path: str):
    """The groups whose check files mention a distinctive public name
    `path` declares, or None for every group."""
    declared_names = declared(path, public_only=True)
    # The file of a type many groups use (CefPage, CefRuntime, a view):
    # what it does reaches every page.
    limit = len(group_words()) * CORE_TYPE_SHARE
    for name in declared_types(path):
        if sum(name in w for w in group_words().values()) > limit:
            return None
    names = distinctive(declared_names)
    if not names:
        return None
    groups = {g for g, found in group_words().items() if not found.isdisjoint(names)}
    return groups or None


def groups_for(path: str, config: dict):
    """(groups or None for every group, reason)."""
    if matches(path, config["everything"]):
        return None, "everything glob"
    if matches(path, config["noSelfTest"]):
        return set(), "noSelfTest glob"
    named = {g for g, globs in config["groups"].items() if matches(path, globs)}
    if path.startswith("Examples/Sources/SelfTest/"):
        groups = selftest_file_groups(path)
        if groups is None:
            return None, "SelfTest file shared by every group" if path.endswith(".swift") else "SelfTest resource"
        return groups | named, "SelfTest check file"
    if named:
        return named, "test-impact.json"
    if path.startswith("Sources/") and path.endswith(".swift"):
        groups = library_file_groups(path)
        if groups is None:
            return None, "library file of a core type, or with no public name a group mentions"
        return groups, "public names mentioned by the groups' checks"
    return None, "not mapped"


def swift_blocks(source: str) -> list:
    """The ```swift blocks of a document, as Scripts/check-doc-samples.py
    finds them."""
    lines = source.splitlines()
    blocks, index = [], 0
    while index < len(lines):
        if lines[index].strip() == "```swift":
            end = index + 1
            while end < len(lines) and lines[end].strip() != "```":
                end += 1
            blocks.append("\n".join(lines[index + 1:end]))
            index = end
        index += 1
    return blocks


def samples_changed(path: str, base) -> bool:
    """Whether a document's Swift samples differ from `base`'s: a change
    of its prose alone compiles nothing new."""
    if base is None:
        return True
    before = subprocess.run(["git", "-C", str(ROOT), "show", f"{base}:{path}"], capture_output=True, text=True)
    return swift_blocks(before.stdout if before.returncode == 0 else "") != swift_blocks(text(path))


def select(changed: list, base=None) -> dict:
    config = load_config()
    order = [g for g, _ in check_groups()]
    code_files = [p for p in changed if matches(p, TARGET_GLOBS) or not matches(p, DOC_GLOBS)]
    result = {
        "code": bool(code_files),
        "samples": any(matches(p, SAMPLE_GLOBS) and samples_changed(p, base) for p in changed),
        "apps": any(matches(p, APP_GLOBS) for p in code_files),
        "reasons": {},
    }
    selected = set(config["smoke"]) if code_files else set()
    every = False
    for path in code_files:
        groups, reason = groups_for(path, config)
        result["reasons"][path] = reason + ("" if groups is None else f": {', '.join(sorted(groups)) or 'smoke'}")
        if groups is None:
            every = True
        else:
            selected |= groups
    result["groups"] = "all" if every else [g for g in order if g in selected]
    result["sanitize"] = any(matches(p, SANITIZE_GLOBS) or matches(p, config["everything"]) for p in code_files)
    return result


def plan(result: dict, timings_path: Path) -> dict:
    """Adds `shards` and `seconds` to a selection."""
    timings = json.loads(TIMINGS.read_text())
    try:
        timings.update(json.loads(Path(timings_path).read_text()))
    except (OSError, ValueError, TypeError):
        pass
    order = [g for g, _ in check_groups()]
    groups = order if result["groups"] == "all" else result["groups"]
    cost = {g: timings.get(g, DEFAULT_GROUP_SECONDS) + GROUP_OVERHEAD_SECONDS for g in groups}
    total = sum(cost.values()) + (APPS_SECONDS if result["apps"] else 0)
    count = 0 if not groups else max(1, min(MAX_SHARDS, math.ceil(total / SHARD_SECONDS)))
    load = [APPS_SECONDS if result["apps"] and i == 0 else 0 for i in range(count)]
    parts = [[] for _ in range(count)]
    for group in sorted(groups, key=lambda g: (-cost[g], order.index(g))):
        index = min(range(count), key=lambda i: (load[i], i))
        load[index] += cost[group]
        parts[index].append(group)
    result["shards"] = [{"index": i + 1, "groups": ",".join(g for g in order if g in part),
                         "seconds": round(load[i]), "apps": bool(result["apps"] and i == 0)}
                        for i, part in enumerate(parts)]
    result["seconds"] = round(max(load, default=0))
    return result


def merge_timings(out: str, inputs: list) -> int:
    """Writes {group: seconds} from SelfTest's SELFTEST_JSON files."""
    timings = {}
    for path in inputs:
        try:
            document = json.loads(Path(path).read_text())
        except (OSError, ValueError):
            continue
        for run in document.get("groups", []):
            if run.get("outcome") == "finished":
                timings[run["name"]] = round(run["durationSeconds"], 1)
    Path(out).write_text(json.dumps(timings, indent=1, sort_keys=True) + "\n")
    print(f"select-tests: timings of {len(timings)} groups written to {out}")
    return 0


def run_check() -> int:
    config = load_config()
    names = [g for g, _ in check_groups()]
    problems = []
    for group in names:
        if group not in config["groups"]:
            problems.append(f"group '{group}' has no entry in test-impact.json's groups")
        if not group_files()[group]:
            problems.append(f"group '{group}': no SelfTest file declares its check function")
    for group in config["groups"]:
        if group not in names:
            problems.append(f"test-impact.json names '{group}', which SelfTest.checkGroups does not have")
    for group in config["smoke"]:
        if group not in names:
            problems.append(f"smoke group '{group}' is not in SelfTest.checkGroups")
    globs = config["everything"] + config["noSelfTest"] + [g for v in config["groups"].values() for g in v]
    for glob in globs:
        if not any(fnmatch.fnmatchcase(p, glob) for p in tracked_files()):
            problems.append(f"glob '{glob}' matches no file")
    for problem in problems:
        print(f"select-tests: {problem}", file=sys.stderr)
    library = [p for p in tracked_files() if p.startswith("Sources/") and p.endswith(".swift")]
    traced = sum(1 for p in library if groups_for(p, config)[0] is not None)
    print(f"select-tests: {len(names)} groups mapped; {traced} of {len(library)} library files "
          f"select a subset of the groups, the rest every group")
    return 1 if problems else 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--base", help="select for the files changed between this commit and HEAD")
    source.add_argument("--files", nargs="*", help="select for these files")
    source.add_argument("--all", action="store_true", help="select everything")
    source.add_argument("--check", action="store_true", help="check the mapping")
    source.add_argument("--explain", metavar="FILE", help="print what one file selects, and why")
    source.add_argument("--merge-timings", nargs="+", metavar="PATH",
                        help="write the groups' durations from SELFTEST_JSON files to the first path")
    parser.add_argument("--timings", default=str(TIMINGS), help="group durations to split by")
    args = parser.parse_args()
    if args.check:
        return run_check()
    if args.explain:
        groups, reason = groups_for(args.explain, load_config())
        print(f"{args.explain}: {reason}: " + ("every group" if groups is None else ", ".join(sorted(groups)) or "smoke"))
        return 0
    if args.merge_timings:
        return merge_timings(args.merge_timings[0], args.merge_timings[1:])
    if args.all:
        result = {"code": True, "samples": True, "sanitize": True, "apps": True, "groups": "all", "reasons": {}}
    else:
        changed = args.files
        if args.base:
            changed = subprocess.run(["git", "-C", str(ROOT), "diff", "--name-only", args.base, "HEAD"],
                                     check=True, capture_output=True, text=True).stdout.split()
        result = select(changed, args.base)
    print(json.dumps(plan(result, args.timings), indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
