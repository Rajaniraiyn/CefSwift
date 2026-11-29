#!/usr/bin/env python3
"""Compiles the Swift samples in README.md, docs/*.md, www/pages/ and skills/
against CefSwift.

Each fenced ```swift block becomes a file of a scratch package that depends
on this checkout's CefSwiftUI, CefPasskeys, CefChromium and CefProtectedMedia, and the package is built for macOS 14, the
oldest system CefSwift supports. A block compiles as one of:

- declarations (types, `@main` apps): inside an enum of its own, with
  `@main` removed, so that blocks can reuse names;
- members (`@State var`, `static var`, `var body` at the left margin):
  inside a struct of its own;
- statements, functions included: inside an async throwing `@MainActor`
  function.

Samples use names a real app defines (`page`, `options`, `openTab`, …).
PRELUDE declares them, as stubs; it declares no CefSwift API. A sample
that needs a name it does not have fails, and so does one that uses API
CefSwift does not have.

A sample that imports `CefKit` and neither `SwiftUI` nor `CefSwiftUI` is
an AppKit app's: it compiles in a target of its own that depends on the
`CefKit` product only, with no prelude and no added imports, so it proves
that what it shows needs no SwiftUI.

    Scripts/check-doc-samples.py            # build every sample
    Scripts/check-doc-samples.py --list     # print the samples and how each compiles

Blocks that are files of one app, which use each other's types, start with
the file's path as a comment (`// Sources/MyBrowser/TopBar.swift`): the
blocks of a document under one `Sources/<App>/` compile together as one
sample.

A sample that needs a later macOS says so in a comment (`// macOS 15`) and
compiles as available from it.

Samples write `@State`, as apps do. The Command Line Tools' macOS 27 SDK
makes `@State` a macro whose plugin only Xcode ships, so the samples
compile with it spelled `@DocState`, an alias of the property wrapper
(docs/bundling.md#without-xcode): the same type, and a build that works
with the tools alone.

The scratch package is .build/doc-samples (or --scratch), so a second run
reuses the build: each sample's file is named by its content and written
only when it changed, and one whose sample went away is emptied, so only
new or changed samples recompile. A block
that is not Swift for the app, such as a Package.swift manifest, is left
out; mark one to leave out by putting `// doc-samples: skip` in it.
"""

import argparse
import hashlib
import re
import subprocess
import textwrap
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOCUMENTS = [
    ROOT / "README.md",
    *sorted((ROOT / "docs").glob("*.md")),
    # The website's page openings and the agent skills.
    *sorted((ROOT / "www" / "pages").glob("**/*.md")),
    *sorted((ROOT / "skills").glob("**/*.md")),
]

PRELUDE = """\
import AppKit
import CefChromium
import CefPasskeys
import CefSwiftUI
import SwiftUI

// Names the samples use that an app defines. Stubs only: no CefSwift API.

@MainActor var page = CefPage()
@MainActor var tab = CefPage()
@MainActor var pageConfiguration = CefPage.Configuration()
@MainActor var configuration = CefRuntime.Configuration.embedded
@MainActor var window = CefWindow(page: CefPage())
@MainActor var profile = CefProfile.default
@MainActor var bridge = CefBridge(name: "app")
@MainActor var store = CefKeychainPasskeyStore()
@MainActor var documents = DocumentStore()
@MainActor var controller = BrowserController()
@MainActor var policy = Policy()
@MainActor var settings = AppSettings()
@MainActor var statusBanner = NSView()
@MainActor var addressField = NSView()
@MainActor var qrButton = NSView()
@MainActor var fallbackIcon = NSImage()
@MainActor var recentDocument: URL? = nil
@MainActor var nameField = NSView()
@MainActor var browserView = NSView()
@MainActor var sendButton = NSView()
let url = URL(string: "https://example.com")!
let home = URL(string: "https://example.com")!
let cookie = HTTPCookie()

struct Size: Decodable { var w: Double; var h: Double }
struct Document: Decodable {}
enum AppError: Error { case forbidden }
struct DocumentStore { func save(_ document: Document) throws {} }
struct AppSettings { var blockedHosts: [String] = [] }
@MainActor final class Library { var html = "" }
struct MediaLibrary: Sendable { func file(for url: URL?) -> URL? { nil } }

@MainActor final class BrowserController: CefPageDelegate { func openTab() {} }
@MainActor final class Policy: CefPageDelegate {}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {}

@MainActor func openTab(_ url: URL?) {}
@MainActor func openTab(_ url: URL?, inBackground: Bool) {}
@MainActor func search(_ text: String) {}
@MainActor func askUser(about kinds: CefPermissionRequest.Kinds, from origin: String?) async -> Bool { true }
@MainActor func askUserRemembering(about kinds: CefPermissionRequest.Kinds, from origin: String?) async -> (Bool, Bool) { (true, false) }
@MainActor func chooseFolder() async -> URL? { nil }
@MainActor func showLock() {}
@MainActor func showWarning() {}
@MainActor func confirm(_ message: String) async -> Bool { true }
@MainActor func choose(from passkeys: [CefPasskey]) async -> CefPasskey? { nil }

struct ContentView: View { var body: some View { EmptyView() } }
struct NavigationButtons: View { let page: CefPage; var body: some View { EmptyView() } }
struct AddressBar: View { let page: CefPage; var body: some View { EmptyView() } }
struct AddressField: View { let page: CefPage; var body: some View { EmptyView() } }
struct MyIndicator: View { let page: CefPage; var body: some View { EmptyView() } }
struct LinkStatus: View { let page: CefPage; var body: some View { EmptyView() } }
struct FindBar: View { let session: CefFindSession; var body: some View { EmptyView() } }
struct TabIcon: View { let page: CefPage; var body: some View { EmptyView() } }
struct StatusBubble: View { let text: String; var body: some View { EmptyView() } }
struct QRCodeView: View { let url: URL?; var body: some View { EmptyView() } }
"""

DECLARATION = re.compile(r"^(@main|@MainActor|@Observable|@objc|struct |final class |class |enum |actor |extension |protocol )")
MEMBER = re.compile(r"^(@State |@Environment|static var |static let |var body|private var |let [a-z]\w*: )")
GLOBAL_ACTOR_VAR = re.compile(r"^@\w+Actor var ")
# The contents of a file whose sample was changed or removed.
NO_SAMPLE = "// No longer a sample.\n"
STALE_LIMIT = 100


def samples():
    """(document, line, source) for each ```swift block."""
    for document in DOCUMENTS:
        lines = document.read_text().splitlines()
        index = 0
        while index < len(lines):
            if lines[index].strip() == "```swift":
                start = index + 1
                end = start
                while end < len(lines) and lines[end].strip() != "```":
                    end += 1
                # A block inside a list item is indented with it.
                yield document, start + 1, textwrap.dedent("\n".join(lines[start:end]))
                index = end
            index += 1


APP = re.compile(r"\A// Sources/([^/\s]+)/\S+\.swift\s*$", re.MULTILINE)


def join_apps(found):
    """Joins the blocks of one document that name the same app."""
    joined, apps = [], {}
    for document, line, source in found:
        match = APP.search(source)
        if not match:
            joined.append((document, line, source))
            continue
        key = (document, match.group(1))
        if key in apps:
            index = apps[key]
            first_document, first_line, first_source = joined[index]
            joined[index] = (first_document, first_line, first_source + "\n" + source)
        else:
            apps[key] = len(joined)
            joined.append((document, line, source))
    return joined


def kind(source):
    if "import PackageDescription" in source or "doc-samples: skip" in source:
        return "skipped"
    top = [line for line in source.splitlines()
           if line and not line[0].isspace() and not line.startswith(("//", "}", ")", "]", "import "))]
    if top and all(DECLARATION.match(line) for line in top):
        return "declarations"
    if top and MEMBER.match(top[0]):
        return "members"
    return "statements"


def is_appkit_only(source):
    imports = {line.strip() for line in source.splitlines() if line.startswith("import ")}
    return "import CefKit" in imports and not imports & {"import SwiftUI", "import CefSwiftUI"}


def render(key, source):
    """The Swift file for a sample, and the imports it hoists."""
    lines = source.splitlines()
    imports = [line for line in lines if line.startswith("import ")]
    body = [line for line in lines if not line.startswith("import ")]
    sample_kind = kind(source)
    name = f"DocSample_{key}"
    # A sample that says, in a comment, that it needs a later macOS.
    newer = re.search(r"//.*\bmacOS (1[5-9]|2\d)\b", source)
    available = f"@available(macOS {newer.group(1)}, *)\n" if newer else ""
    if sample_kind == "declarations":
        body = [line for line in body if line.strip() != "@main"]
        text = f"{available}enum {name} {{\n" + "\n".join(body) + "\n}\n"
    elif sample_kind == "members":
        text = f"{available}@MainActor struct {name} {{\n" + "\n".join(body) + "\n}\n"
    else:
        hoisted = [line for line in body if GLOBAL_ACTOR_VAR.match(line)]
        body = [line for line in body if not GLOBAL_ACTOR_VAR.match(line)]
        text = ("\n".join(hoisted) + f"\n{available}@MainActor func docSample_{key}() async throws {{\n"
                + "\n".join(body) + "\n}\n")
    return imports, text


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--scratch", type=Path, default=ROOT / ".build" / "doc-samples")
    parser.add_argument("--list", action="store_true")
    args = parser.parse_args()

    found = join_apps(list(samples()))
    if args.list:
        for number, (document, line, source) in enumerate(found, 1):
            appkit = ", AppKit only" if is_appkit_only(source) else ""
            print(f"{number:3} {document.relative_to(ROOT)}:{line} {kind(source)}{appkit}")
        return 0

    package = args.scratch
    sources = package / "Sources" / "DocSamples"
    appkit_sources = package / "Sources" / "AppKitDocSamples"
    files = {package / "Package.swift": f"""\
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DocSamples",
    platforms: [.macOS(.v14)],
    dependencies: [.package(name: "CefSwift", path: "{ROOT}")],
    targets: [
        .target(name: "DocSamples", dependencies: [
            .product(name: "CefSwiftUI", package: "CefSwift"),
            .product(name: "CefPasskeys", package: "CefSwift"),
            .product(name: "CefChromium", package: "CefSwift"),
            .product(name: "CefProtectedMedia", package: "CefSwift"),
        ]),
        // Samples for AppKit apps: CefKit only, no SwiftUI.
        .target(name: "AppKitDocSamples", dependencies: [
            .product(name: "CefKit", package: "CefSwift"),
        ]),
    ]
)
""",
             sources / "Prelude.swift": PRELUDE + "\n/// `@State` without its macro (module docstring).\ntypealias DocState = SwiftUI.State\n",
             # A target needs a source file even when no sample is AppKit only.
             appkit_sources / "Empty.swift": "import CefKit\n"}
    origins = {}
    for document, line, source in found:
        if kind(source) == "skipped":
            continue
        # Named by its content, not its position, so that a sample nobody
        # changed keeps its file and the next build does not recompile it.
        key = hashlib.sha256(source.encode()).hexdigest()[:12]
        while f"Sample_{key}.swift" in origins:
            key += "x"
        imports, text = render(key, source)
        text = re.sub(r"@State\b", "@DocState", text)
        file = (appkit_sources if is_appkit_only(source) else sources) / f"Sample_{key}.swift"
        added = set() if is_appkit_only(source) else {"import AppKit", "import CefSwiftUI", "import SwiftUI"}
        header = "\n".join(sorted(set(imports) | added))
        files[file] = f"{header}\n\n{text}"
        origins[file.name] = f"{document.relative_to(ROOT)}:{line}"
    # A file that is no longer a sample is emptied, not removed: the
    # compiler rebuilds a whole module when one of its files goes away.
    # Past STALE_LIMIT of them, they go, at the cost of that one rebuild.
    stale = []
    for directory in (sources, appkit_sources):
        directory.mkdir(parents=True, exist_ok=True)
        stale += [path for path in directory.iterdir() if path not in files]
    for path in stale:
        if len(stale) > STALE_LIMIT:
            path.unlink()
        else:
            files[path] = NO_SAMPLE
    for file, content in files.items():
        if not file.is_file() or file.read_text() != content:
            file.write_text(content)

    print(f"Building {len(origins)} samples in {package}…", flush=True)
    result = subprocess.run(
        ["swift", "build", "--package-path", str(package), "-Xswiftc", "-no-color-diagnostics"],
        capture_output=True, text=True)
    output = re.sub(r"\x1b\[[0-9;]*m", "", result.stdout + result.stderr)
    errors = sorted({line.strip() for line in output.splitlines() if ": error: " in line and "Sample" in line})
    for line in errors:
        match = re.search(r"(Sample_\w+\.swift)", line)
        origin = origins.get(match.group(1)) if match else None
        print(f"{origin}: {line}" if origin else line)
    if result.returncode != 0:
        if not errors:
            print("\n".join(line for line in output.splitlines() if "error" in line))
        print(f"FAILED: doc samples do not compile (generated sources in {sources}).")
        return 1
    print(f"All {len(origins)} samples compile.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
