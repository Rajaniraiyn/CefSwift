#!/usr/bin/env python3
"""Measures a CefSwift browser (the Browser example) beside other browsers:
launch to first paint, memory with 1, 10 and 16 tabs, memory after
discarding background tabs, CPU while idle, and app size.

    Scripts/bench/bench.py --cefswift Examples/dist/Browser.app \\
        --chrome "/path/Google Chrome for Testing.app" --json results.json

Browsers measured, each one at a time, when found:

- `cefswift`: the Browser example, bundled (`--cefswift`).
- `chrome`: Google Chrome (`--chrome`, default /Applications/Google Chrome.app),
  or Chrome for Testing given the same way.
- `safari`: Safari, only when it is not already running.
- `arc`, `dia`, `helium`: Chromium-based, when installed in /Applications.

`--browsers cefswift,chrome` measures only those.

What it does not touch. Every Chromium-based browser starts as a new
instance (`open -n`) on a temporary profile of its own (`--user-data-dir`,
or `-cacheDirectory` for CefSwift), with `--use-mock-keychain`, so a copy
the user has open keeps running and their profile is not read. Safari has
no separate profiles, so it runs on the user's own; it is measured only
when it is not running, and is started with `-ApplePersistenceIgnoreState
YES` so it does not reopen windows. Its history keeps the test pages.
Every browser is quit by its process identifier, never by name.

Pages. `pages.py` generates sixteen fixed pages, each on a site of its own
(`pN.localhost`), and this script serves them from a server on this Mac
with `Cache-Control: no-store`, so the network plays no part and every
load is the same. Each page reports its load and first contentful paint
to the server.

Processes. A browser's processes are the ones it started (descendants of
its main process) and the ones macOS counts as its own (the responsible
process, which covers WebKit's XPC services for Safari). Memory is the sum
of their physical footprint (the `footprint` tool's total, the figure
Activity Monitor shows; 1 MiB is 2^20 bytes); CPU is the sum of their user
and system time over a window, as a percentage of one core.

Scenarios, for each browser:

1. Launch (`launch`): from running `open` to the first contentful paint of
   one page, as the page reports it. `first`: a new, empty profile each
   run. `relaunch`: one profile, after a discarded warm-up run. The
   system's file cache is warm in both (clearing it needs root: pass
   `--purge` to run `sudo purge` before each first-launch run). Every
   browser is started the same way for these runs, by `open -n -a` with
   its arguments; the CefSwift browser gets no FIFO here, and is quit by
   its pid as the others are.
2. Footprint (`tabs`): a relaunch with 1, 10 and 16 tabs, one per page.
   Chrome loads a background tab opened from the command line only once it
   is shown, so in Chromium browsers the script shows each tab once over
   the DevTools protocol, then the first again.
   Once every page has loaded, the script waits `--settle` seconds, reads
   the footprint three times two seconds apart (median), then measures CPU
   over `--cpu-window` seconds.
3. Discarding (with 10 and 16 tabs): every tab but the one in front is
   discarded (CefSwift: `CefPage.discard()` through the Browser example's
   `-benchmark` input; Chromium browsers: `chrome://discards` over the
   DevTools protocol, which those runs open with `--remote-debugging-port`;
   Safari cannot be told to), then after `--settle` seconds the footprint
   is read again.

Each scenario runs `--runs` times; the summary gives the median and range.
Before every run the profile's record of its last session (`Sessions`) is
removed, so no browser restores tabs from the run before. A tab run in
which not every page loaded is kept apart (`incomplete` in the JSON) and
run again, twice at most.
`--max-load` waits before each run until the one-minute load average is
below it (up to `--quiet-timeout`), and every run records the load average
it started at.
The machine, power source, Low Power Mode, memory pressure and each
browser's version go into the JSON. Keep the Mac otherwise idle, the
screen unlocked and awake (the script runs `caffeinate -d`), and let the
windows be seen: a covered window does not paint.
"""

import argparse
import base64
import ctypes
import http.server
import json
import os
import pathlib
import plistlib
import re
import shutil
import signal
import socket
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import pages  # noqa: E402

MIB = 1024 * 1024


# MARK: - Page server

class Beacons:
    def __init__(self):
        self.lock = threading.Lock()
        self.events = []

    def add(self, event):
        with self.lock:
            self.events.append(event)

    def of(self, run):
        with self.lock:
            return [event for event in self.events if event.get("run") == run]


def serve(port, beacons):
    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *_):
            pass

        def do_GET(self):
            host = (self.headers.get("Host") or "").split(":")[0]
            match = re.fullmatch(r"p(\d+)\.localhost", host)
            index = int(match.group(1)) if match else 0
            if self.path.split("?")[0] != "/" or not 1 <= index <= pages.COUNT:
                self.send_response(404)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            body = PAGE_CACHE[index]
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            length = int(self.headers.get("Content-Length") or 0)
            data = self.rfile.read(length)
            try:
                event = json.loads(data)
                event["received"] = time.time() * 1000
                beacons.add(event)
            except ValueError:
                pass
            self.send_response(204)
            self.send_header("Content-Length", "0")
            self.end_headers()

    class Server(http.server.ThreadingHTTPServer):
        address_family = socket.AF_INET6
        daemon_threads = True

        def server_bind(self):
            # Both ::1 and 127.0.0.1: browsers try either for *.localhost.
            self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
            super().server_bind()

    server = Server(("::", port), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


PAGE_CACHE = {index: pages.page(index).encode() for index in range(1, pages.COUNT + 1)}


# MARK: - Processes

libc = ctypes.CDLL(None)
libc.responsibility_get_pid_responsible_for_pid.argtypes = [ctypes.c_int]
libc.responsibility_get_pid_responsible_for_pid.restype = ctypes.c_int


class RusageInfoV2(ctypes.Structure):
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(name, ctypes.c_uint64) for name in (
        "user_time", "system_time", "pkg_idle_wkups", "interrupt_wkups", "pageins", "wired_size",
        "resident_size", "phys_footprint", "proc_start_abstime", "proc_exit_abstime",
        "child_user_time", "child_system_time", "child_pkg_idle_wkups", "child_interrupt_wkups",
        "child_pageins", "child_elapsed_abstime", "diskio_bytesread", "diskio_byteswritten")]


class Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


libc.proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.POINTER(RusageInfoV2)]
_timebase = Timebase()
libc.mach_timebase_info(ctypes.byref(_timebase))


def cpu_seconds(pid):
    """User and system time of `pid` in seconds, or None once it is gone.
    rusage times are in Mach absolute time units."""
    info = RusageInfoV2()
    if libc.proc_pid_rusage(pid, 2, ctypes.byref(info)) != 0:
        return None
    return (info.user_time + info.system_time) * _timebase.numer / _timebase.denom / 1e9


def process_table():
    output = subprocess.run(["ps", "-A", "-o", "pid=,ppid=,args="],
                            capture_output=True, text=True, check=True).stdout
    table = {}
    for line in output.splitlines():
        parts = line.split(None, 2)
        if len(parts) >= 2:
            table[int(parts[0])] = (int(parts[1]), parts[2] if len(parts) > 2 else "")
    return table


def browser_processes(main):
    """{pid: args} of the processes `main` started or is responsible for."""
    table = process_table()
    found, frontier = {}, [main]
    while frontier:
        pid = frontier.pop()
        if pid in table and pid not in found:
            found[pid] = table[pid][1]
            frontier += [child for child, (parent, _) in table.items() if parent == pid]
    for pid, (_, args) in table.items():
        if pid not in found and libc.responsibility_get_pid_responsible_for_pid(pid) == main:
            found[pid] = args
    return found


def footprint(pids):
    """(total bytes, {pid: bytes}) from the `footprint` tool."""
    with tempfile.NamedTemporaryFile(suffix=".json") as output:
        command = ["footprint", "-j", output.name]
        for pid in pids:
            command += ["-p", str(pid)]
        subprocess.run(command, capture_output=True, check=False)
        try:
            data = json.load(open(output.name))
        except ValueError:
            return 0, {}
    return data.get("total footprint", 0), {entry["pid"]: entry.get("footprint", 0) for entry in data.get("processes", []) if "pid" in entry}


def process_kind(args):
    """A short name for what a process does, for the per-process table."""
    match = re.search(r"--type=(\S+)", args)
    if match:
        kind = match.group(1)
        if kind == "utility":
            sub = re.search(r"--utility-sub-type=(\S+)", args)
            kind = "utility:" + (sub.group(1).split(".")[-1] if sub else "?")
        return kind
    name = args.split(" -")[0].split("/")[-1]
    for webkit in ("WebContent", "GPU", "Networking"):
        if f"com.apple.WebKit.{webkit}" in args:
            return f"webkit:{webkit}"
    if "crashpad" in args:
        return "crashpad"
    return name or "?"


def memory_pressure():
    """1 normal, 2 warning, 4 critical."""
    output = subprocess.run(["sysctl", "-n", "kern.memorystatus_vm_pressure_level"],
                            capture_output=True, text=True).stdout.strip()
    return int(output) if output.isdigit() else None


# MARK: - Browsers

def bundle_executable(app):
    with open(app / "Contents/Info.plist", "rb") as file:
        info = plistlib.load(file)
    return app / "Contents/MacOS" / info["CFBundleExecutable"], info


class Browser:
    """One browser to measure. Subclasses say how to start it on a
    profile, how to find its main process, and how to discard tabs."""

    can_discard = False
    has_profiles = True

    def __init__(self, name, app):
        self.name = name
        # Safari's path in /Applications is a link into a cryptex.
        self.app = pathlib.Path(app).resolve()
        self.executable, self.info = bundle_executable(self.app)
        self.version = self.info.get("CFBundleShortVersionString", "?")

    def launch_arguments(self, urls, profile, discardable):
        raise NotImplementedError

    def open(self, urls, profile, discardable=False):
        """Starts the browser; returns the time `open` ran and its main pid."""
        arguments = self.launch_arguments(urls, profile, discardable)
        started = time.time()
        subprocess.run(["open", "-n", "-a", str(self.app), "--args", *arguments], check=True)
        return started, self.find_main(profile)

    def find_main(self, profile, timeout=30):
        deadline = time.time() + timeout
        while time.time() < deadline:
            for pid, (_, args) in process_table().items():
                if args.startswith(str(self.executable)) and str(profile) in args and "--type=" not in args:
                    return pid
            time.sleep(0.05)
        raise RuntimeError(f"{self.name}: its process did not appear")

    def discard_background_tabs(self, main, profile):
        return None

    def show_each_tab(self, profile, urls):
        """Makes sure every tab loads; the CefSwift browser and Safari load
        theirs as they open."""

    def quit(self, main):
        terminate(main)


def terminate(main, timeout=30):
    """SIGTERM, then SIGKILL; then waits for the browser's other processes."""
    others = browser_processes(main)
    try:
        os.kill(main, signal.SIGTERM)
    except ProcessLookupError:
        pass
    deadline = time.time() + timeout
    while time.time() < deadline and pid_alive(main):
        time.sleep(0.1)
    if pid_alive(main):
        os.kill(main, signal.SIGKILL)
    deadline = time.time() + 15
    while time.time() < deadline and any(pid_alive(pid) for pid in others):
        time.sleep(0.2)


def pid_alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def devtools_port(profile):
    """The port of a browser started with `--remote-debugging-port=0`."""
    port_file = pathlib.Path(profile) / "DevToolsActivePort"
    deadline = time.time() + 20
    while not port_file.exists() and time.time() < deadline:
        time.sleep(0.1)
    return int(port_file.read_text().split()[0])


def clear_previous_session(profile):
    """Removes the profile's record of the last session, so every run
    starts without one to restore, whatever the one before it left."""
    for sessions in [*pathlib.Path(profile).glob("*/Sessions"), *pathlib.Path(profile).glob("*/Sessions_Encrypted")]:
        shutil.rmtree(sessions, ignore_errors=True)


def enable_debug_pages(profile):
    """chrome://discards is one of Chromium's internal debugging pages,
    which it serves only once they are turned on in Local State. The port
    file of the run before is removed, so the new one is the one read."""
    (pathlib.Path(profile) / "DevToolsActivePort").unlink(missing_ok=True)
    state_file = pathlib.Path(profile) / "Local State"
    state = json.loads(state_file.read_text()) if state_file.exists() else {}
    state["internal_only_uis_enabled"] = True
    state_file.parent.mkdir(parents=True, exist_ok=True)
    state_file.write_text(json.dumps(state))


class Chromium(Browser):
    """Chrome and the browsers built on it, each on a profile of its own."""

    can_discard = True

    def launch_arguments(self, urls, profile, discardable):
        arguments = [f"--user-data-dir={profile}", "--no-first-run", "--no-default-browser-check",
                     "--use-mock-keychain"]
        if discardable:
            arguments.append("--remote-debugging-port=0")
        return arguments + list(urls)

    def open(self, urls, profile, discardable=False):
        clear_previous_session(profile)
        if discardable:
            enable_debug_pages(profile)
        return super().open(urls, profile, discardable)

    def show_each_tab(self, profile, urls):
        """Chrome loads a background tab opened from the command line only
        once it is shown (4 of 10 had loaded after 120 s): show each tab
        once, as a person going through them would, then the first."""
        if len(urls) < 2:
            return
        port = devtools_port(profile)
        deadline = time.time() + 60
        targets = []
        while time.time() < deadline:
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list", timeout=10) as response:
                listed = json.load(response)
            targets = [target for target in listed if target.get("type") == "page"
                       and any(target.get("url", "").startswith(url.split("?")[0]) for url in urls)]
            if len(targets) >= len(urls):
                break
            time.sleep(0.5)
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/version", timeout=10) as response:
            connection = WebSocket(json.load(response)["webSocketDebuggerUrl"])
        order = {url.split("?")[0]: index for index, url in enumerate(urls)}
        targets.sort(key=lambda target: order.get(target["url"].split("?")[0], 0))
        for target in targets[1:] + targets[:1]:
            connection.call("Target.activateTarget", {"targetId": target["id"]})
            time.sleep(1)

    def discard_background_tabs(self, main, profile):
        return discard_through_devtools(devtools_port(profile))


class CefSwift(Browser):
    """The Browser example. `-benchmark YES` reads commands from standard
    input, which `open --stdin` connects to a FIFO: `discard` discards
    every hidden tab; closing it quits the browser."""

    can_discard = True

    def __init__(self, name, app, extra=()):
        super().__init__(name, app)
        self.fifo = None
        self.output = None
        self.extra = list(extra)

    def launch_arguments(self, urls, profile, discardable):
        # Chromium's switches pass through: the DevTools port for
        # chrome://discards when CefKit's discard() refuses.
        devtools = ["--remote-debugging-port=0"] if discardable else []
        return [*devtools, "-benchmark", "YES", "-cacheDirectory", str(profile), "-urls", " ".join(urls),
                # The browser's own Memory Saver stays out of the way: the
                # script discards when it measures discarding.
                "-memorySaver", "off", "-restoresWindowsOnLaunch", "NO",
                "-ApplePersistenceIgnoreState", "YES", *self.extra]

    def open_for_launch(self, urls, profile):
        """Started as the other browsers are, without the FIFO and output
        files: `open` handing standard input and output to the app put
        about 40 ms (the median of ten) before its first page. A launch
        run needs no commands; `quit` then ends it by its pid."""
        clear_previous_session(profile)
        arguments = self.launch_arguments(urls, profile, False)
        arguments = arguments[2:] if arguments[:2] == ["-benchmark", "YES"] else arguments
        started = time.time()
        subprocess.run(["open", "-n", "-a", str(self.app), "--args", *arguments], check=True)
        return started, self.find_main(profile)

    def open(self, urls, profile, discardable=False):
        clear_previous_session(profile)
        if discardable:
            enable_debug_pages(profile)
        directory = pathlib.Path(tempfile.mkdtemp(prefix="cefswift-bench-io-"))
        fifo = directory / "stdin"
        os.mkfifo(fifo)
        # Read-write, so neither end waits for the other to open.
        self.fifo = os.open(fifo, os.O_RDWR)
        self.output = directory / "stdout"
        self.output.touch()
        arguments = self.launch_arguments(urls, profile, discardable)
        started = time.time()
        subprocess.run(["open", "-n", "--stdin", str(fifo), "--stdout", str(self.output), "--stderr", str(directory / "stderr"),
                        "-a", str(self.app), "--args", *arguments], check=True)
        return started, self.find_main(profile)

    def discard_background_tabs(self, main, profile):
        """CefKit's `CefPage.discard()` on every background tab, through the
        Browser's `discard` command; then what it refused, through
        chrome://discards as for the other Chromium browsers."""
        before = self.output.read_text().count("cefswift-benchmark discarded")
        os.write(self.fifo, b"discard\n")
        result = {"cefkit": None, "cefkit_report": None, "chromium": 0}
        deadline = time.time() + 30
        while time.time() < deadline:
            lines = [line for line in self.output.read_text().splitlines()
                     if line.startswith("cefswift-benchmark discarded")]
            if len(lines) > before:
                result["cefkit_report"] = lines[-1]
                match = re.search(r"discarded (\d+) of (\d+)", lines[-1])
                if match:
                    result["cefkit"] = int(match.group(1))
                    if int(match.group(1)) < int(match.group(2)):
                        result["chromium"] = Chromium.discard_background_tabs(self, main, profile)
                break
            time.sleep(0.2)
        return result

    def quit(self, main):
        if self.fifo is not None:
            os.close(self.fifo)
            self.fifo = None
            deadline = time.time() + 30
            while time.time() < deadline and pid_alive(main):
                time.sleep(0.1)
        terminate(main)


class Safari(Browser):
    has_profiles = False

    def open(self, urls, profile, discardable=False):
        started = time.time()
        subprocess.run(["open", "-a", str(self.app), *urls, "--args", "-ApplePersistenceIgnoreState", "YES"],
                       check=True)
        deadline = time.time() + 30
        while time.time() < deadline:
            for pid, (_, args) in process_table().items():
                if args.startswith(str(self.executable)):
                    return started, pid
            time.sleep(0.05)
        raise RuntimeError("Safari did not start")


def safari_is_running():
    executable, _ = bundle_executable(pathlib.Path("/Applications/Safari.app").resolve())
    return any(args.startswith(str(executable)) for _, (_, args) in process_table().items())


# MARK: - DevTools protocol, for chrome://discards

class WebSocket:
    """Just enough of RFC 6455 for the DevTools protocol: text frames."""

    def __init__(self, url):
        match = re.fullmatch(r"ws://([^/:]+):(\d+)(/.*)", url)
        host, port, path = match.group(1), int(match.group(2)), match.group(3)
        self.socket = socket.create_connection((host, port), timeout=30)
        key = base64.b64encode(os.urandom(16)).decode()
        self.socket.sendall((f"GET {path} HTTP/1.1\r\nHost: {host}:{port}\r\nUpgrade: websocket\r\n"
                             f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\n"
                             "Sec-WebSocket-Version: 13\r\n\r\n").encode())
        response = b""
        while b"\r\n\r\n" not in response:
            response += self.socket.recv(4096)
        if b" 101 " not in response.split(b"\r\n")[0]:
            raise RuntimeError(f"WebSocket upgrade refused: {response[:200]!r}")
        self.buffer = response.split(b"\r\n\r\n", 1)[1]
        self.next_id = 0

    def _read(self, count):
        while len(self.buffer) < count:
            chunk = self.socket.recv(65536)
            if not chunk:
                raise RuntimeError("DevTools connection closed")
            self.buffer += chunk
        data, self.buffer = self.buffer[:count], self.buffer[count:]
        return data

    def send(self, text):
        payload = text.encode()
        header = bytearray([0x81])
        if len(payload) < 126:
            header.append(0x80 | len(payload))
        elif len(payload) < 65536:
            header += bytes([0x80 | 126]) + len(payload).to_bytes(2, "big")
        else:
            header += bytes([0x80 | 127]) + len(payload).to_bytes(8, "big")
        mask = os.urandom(4)
        self.socket.sendall(bytes(header) + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))

    def receive(self):
        message = b""
        while True:
            first, second = self._read(2)
            length = second & 0x7F
            if length == 126:
                length = int.from_bytes(self._read(2), "big")
            elif length == 127:
                length = int.from_bytes(self._read(8), "big")
            message += self._read(length)
            if first & 0x80:
                return message.decode()

    def call(self, method, params=None, session=None):
        self.next_id += 1
        command = {"id": self.next_id, "method": method, "params": params or {}}
        if session:
            command["sessionId"] = session
        self.send(json.dumps(command))
        while True:
            reply = json.loads(self.receive())
            if reply.get("id") == self.next_id:
                if "error" in reply:
                    raise RuntimeError(f"{method}: {reply['error']}")
                return reply.get("result", {})


DISCARD_SCRIPT = """
(async () => {
  // chrome://discards talks to the browser through its DetailsProvider
  // Mojo interface; its module exports the one the page uses. A discarded
  // tab gets a new identifier, so the list is read again after each one.
  const module = await import('chrome://discards/discards.js');
  const provider = module.getOrCreateDetailsProvider();
  const DISCARDED = 5;
  const pages = async () => (await provider.getTabDiscardsInfo()).infos
      .filter(info => info.tabUrl.startsWith('http'));
  const tried = new Set();
  for (let attempt = 0; attempt < 64; attempt++) {
    const next = (await pages()).find(info => info.visibility !== 2 /* visible */
        && info.state !== DISCARDED && !tried.has(info.tabUrl));
    if (!next) break;
    tried.add(next.tabUrl);
    await provider.discardById(next.id, 1 /* urgent */);
  }
  await new Promise(resolve => setTimeout(resolve, 1000));
  return (await pages()).filter(info => info.state === DISCARDED).length;
})()
"""


def discard_through_devtools(port):
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/version", timeout=10) as response:
        socket_url = json.load(response)["webSocketDebuggerUrl"]
    connection = WebSocket(socket_url)
    target = connection.call("Target.createTarget", {"url": "chrome://discards", "background": True})["targetId"]
    session = connection.call("Target.attachToTarget", {"targetId": target, "flatten": True})["sessionId"]
    discarded = None
    for _ in range(50):
        try:
            result = connection.call("Runtime.evaluate", {"expression": DISCARD_SCRIPT, "awaitPromise": True,
                                                          "returnByValue": True}, session=session)
            if "exceptionDetails" in result:
                raise RuntimeError(result["exceptionDetails"].get("exception", {}).get("description", "?"))
            discarded = result["result"].get("value")
            break
        except RuntimeError as error:
            last = error
            time.sleep(0.2)
    else:
        raise last
    connection.call("Target.closeTarget", {"targetId": target})
    return discarded


# MARK: - Scenarios

def wait_for(beacons, run, count, event, timeout):
    """Waits until `count` pages reported `event`; returns their events."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        events = [entry for entry in beacons.of(run) if entry["event"] == event]
        if len({entry["page"] for entry in events}) >= count:
            return events
        time.sleep(0.05)
    return [entry for entry in beacons.of(run) if entry["event"] == event]


QUIET = {"max_load": None, "timeout": 0, "waited": []}


def wait_until_quiet():
    """Waits until the one-minute load average is below `--max-load`, up
    to `--quiet-timeout` seconds; returns the load it started at. Other
    work on the Mac changes launch times and CPU most."""
    deadline = time.time() + QUIET["timeout"]
    while QUIET["max_load"] is not None and os.getloadavg()[0] > QUIET["max_load"] and time.time() < deadline:
        time.sleep(5)
    return round(os.getloadavg()[0], 2)


RUN_COUNTER = [0]


def run_id(browser, label):
    RUN_COUNTER[0] += 1
    return f"{browser.name}-{label}-{RUN_COUNTER[0]}-{int(time.time())}"


def measure_launch(browser, beacons, port, profile, timeout, loads=None):
    """Milliseconds from `open` to the page's first contentful paint. The
    load average before the run goes to `loads`."""
    load = wait_until_quiet()
    if loads is not None:
        loads.append(load)
    run = run_id(browser, "launch")
    opener = getattr(browser, "open_for_launch", browser.open)
    started, main = opener([pages.url(1, port, run)], profile)
    try:
        events = wait_for(beacons, run, 1, "fcp", timeout)
        if not events:
            raise RuntimeError(f"{browser.name}: no first paint within {timeout} s")
        return (min(entry["t"] for entry in events) / 1000 - started) * 1000
    finally:
        browser.quit(main)


def sample_footprint(main):
    processes = browser_processes(main)
    total, per_process = footprint(processes)
    return {
        "total": total,
        "processes": sorted(({"pid": pid, "kind": process_kind(args), "footprint": per_process.get(pid, 0)}
                             for pid, args in processes.items()), key=lambda entry: -entry["footprint"]),
        "pressure": memory_pressure(),
    }


def median_sample(main, count=3, interval=2):
    samples = []
    for index in range(count):
        if index:
            time.sleep(interval)
        samples.append(sample_footprint(main))
    samples.sort(key=lambda sample: sample["total"])
    return samples[len(samples) // 2]


def measure_cpu(main, window):
    """(percent of one core, [{pid, kind, cpu_percent}]) over `window` seconds."""
    processes = browser_processes(main)
    before = {pid: cpu_seconds(pid) for pid in processes}
    time.sleep(window)
    after_processes = browser_processes(main)
    used, by_process = 0.0, []
    for pid, args in after_processes.items():
        now = cpu_seconds(pid)
        if now is None:
            continue
        seconds = now - (before.get(pid) or 0.0)
        used += seconds
        by_process.append({"pid": pid, "kind": process_kind(args), "cpu_percent": round(seconds / window * 100, 3)})
    by_process.sort(key=lambda entry: -entry["cpu_percent"])
    return used / window * 100, by_process


def measure_tabs(browser, beacons, port, profile, count, options):
    load = wait_until_quiet()
    run = run_id(browser, f"tabs{count}")
    discardable = count > 1 and browser.can_discard
    started, main = browser.open([pages.url(index, port, run) for index in range(1, count + 1)],
                                 profile, discardable)
    result = {"tabs": count, "load_average": load}
    try:
        browser.show_each_tab(profile, [pages.url(index, port, run) for index in range(1, count + 1)])
        loads = wait_for(beacons, run, count, "load", options.timeout)
        result["loaded"] = len({entry["page"] for entry in loads})
        result["load_seconds"] = (max(entry["t"] for entry in loads) / 1000 - started) if loads else None
        time.sleep(options.settle)
        result["idle"] = median_sample(main)
        result["cpu_percent"], result["cpu_processes"] = measure_cpu(main, options.cpu_window)
        result["load_average_after_cpu"] = round(os.getloadavg()[0], 2)
        if discardable:
            result["discarded"] = browser.discard_background_tabs(main, profile)
            time.sleep(options.settle)
            result["after_discard"] = median_sample(main)
    finally:
        browser.quit(main)
    return result


def bundle_size(app):
    """(allocated bytes as du counts them, logical bytes of regular files)."""
    allocated = int(subprocess.run(["/usr/bin/du", "-sk", str(app)], capture_output=True, text=True).stdout.split()[0]) * 1024
    logical, seen = 0, set()
    for root, _, files in os.walk(app):
        for name in files:
            info = os.lstat(os.path.join(root, name))
            if (info.st_dev, info.st_ino) in seen or not os.path.isfile(os.path.join(root, name)):
                continue
            seen.add((info.st_dev, info.st_ino))
            logical += info.st_size
    return allocated, logical


def machine():
    def run(*command):
        return subprocess.run(command, capture_output=True, text=True).stdout.strip()

    power = run("pmset", "-g", "batt").splitlines()
    return {
        "model": run("sysctl", "-n", "hw.model"),
        "chip": run("sysctl", "-n", "machdep.cpu.brand_string"),
        "memory_gib": int(run("sysctl", "-n", "hw.memsize")) / 2**30,
        "macos": f"{run('sw_vers', '-productVersion')} ({run('sw_vers', '-buildVersion')})",
        "power": power[0].replace("Now drawing from ", "").strip("'") if power else "?",
        "low_power_mode": "lowpowermode         1" in run("pmset", "-g"),
        "date": time.strftime("%Y-%m-%d %H:%M %Z"),
    }


# MARK: - Summary

def spread(values, unit="", digits=0):
    values = [value for value in values if value is not None]
    if not values:
        return "–"
    middle = statistics.median(values)
    text = f"{middle:.{digits}f}{unit}"
    if len(values) > 1:
        text += f" ({min(values):.{digits}f}–{max(values):.{digits}f})"
    return text


def summarize(results):
    lines = ["| Browser | Version | Size | First launch | Relaunch | 1 tab | 10 tabs | 10, discarded | "
             "16 tabs | 16, discarded | Idle CPU, 16 tabs |",
             "|---|---|---|---|---|---|---|---|---|---|---|"]
    for name, result in results["browsers"].items():
        if "skipped" in result:
            lines.append(f"| {name} | – | skipped: {result['skipped']} |" + " |" * 8)
            continue
        # Only runs in which every tab loaded.
        tabs = {count: [run for run in runs if run["loaded"] == int(count)]
                for count, runs in result.get("tabs", {}).items()}

        def mib(count, key):
            return spread([run[key]["total"] / MIB for run in tabs.get(str(count), []) if key in run], " MiB")

        def processes(count):
            counts = [len(run["idle"]["processes"]) for run in tabs.get(str(count), [])]
            return f"{statistics.median(counts):.0f}" if counts else "–"

        lines.append(
            f"| {name} | {result['version']} | {result['size']['allocated'] / MIB:.0f} MiB "
            f"| {spread(result.get('launch', {}).get('first', []), ' ms')} "
            f"| {spread(result.get('launch', {}).get('relaunch', []), ' ms')} "
            f"| {mib(1, 'idle')}, {processes(1)} proc. | {mib(10, 'idle')}, {processes(10)} proc. "
            f"| {mib(10, 'after_discard')} | {mib(16, 'idle')}, {processes(16)} proc. "
            f"| {mib(16, 'after_discard')} "
            f"| {spread([run.get('cpu_percent') for run in tabs.get('16', [])], ' %', 1)} |")
    return "\n".join(lines)


def per_process(results, count=16):
    """Median footprint (and CPU) per kind of process, with `count` tabs."""
    lines = []
    for name, result in results["browsers"].items():
        runs = [run for run in result.get("tabs", {}).get(str(count), []) if run["loaded"] == count]
        if not runs:
            continue
        kinds = {}
        for run in runs:
            seen = {}
            for process in run["idle"]["processes"]:
                total, number = seen.get(process["kind"], (0, 0))
                seen[process["kind"]] = (total + process["footprint"], number + 1)
            for kind, (total, number) in seen.items():
                kinds.setdefault(kind, []).append((total / MIB, number))
        parts = [f"{kind} ×{statistics.median(n for _, n in values):.0f} "
                 f"{statistics.median(t for t, _ in values):.0f}"
                 for kind, values in sorted(kinds.items(), key=lambda item: -statistics.median(
                     t for t, _ in item[1]))]
        lines.append(f"- {name}: " + ", ".join(parts))
        cpu = {}
        for run in runs:
            seen = {}
            for process in run.get("cpu_processes", []):
                seen[process["kind"]] = seen.get(process["kind"], 0) + process["cpu_percent"]
            for kind, percent in seen.items():
                cpu.setdefault(kind, []).append(percent)
        if cpu:
            lines.append(f"  - CPU: " + ", ".join(
                f"{kind} {statistics.median(values):.2f} %"
                for kind, values in sorted(cpu.items(), key=lambda item: -statistics.median(item[1]))))
    return "\n".join(lines)


# MARK: - Main

def find_browsers(options):
    candidates = []
    if options.cefswift:
        candidates.append((options.cefswift_name, CefSwift, options.cefswift))
    candidates.append(("chrome", Chromium, options.chrome))
    candidates.append(("safari", Safari, "/Applications/Safari.app"))
    for name, path in (("arc", "/Applications/Arc.app"), ("dia", "/Applications/Dia.app"),
                       ("helium", "/Applications/Helium.app")):
        candidates.append((name, Chromium, path))
    chosen = set(options.browsers.split(",")) if options.browsers else None
    browsers, skipped = [], {}
    for name, kind, path in candidates:
        if chosen is not None and name not in chosen:
            continue
        if not path or not pathlib.Path(path).exists():
            skipped[name] = "not installed"
            continue
        if kind is Safari and safari_is_running():
            skipped[name] = "running: measuring it would mean quitting the user's session"
            continue
        if kind is CefSwift:
            browsers.append(CefSwift(name, path, options.cefswift_args.split()))
        else:
            browsers.append(kind(name, path))
    return browsers, skipped


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cefswift", help="the bundled Browser example (Examples/dist/Browser.app)")
    parser.add_argument("--cefswift-args", default="",
                        help="more launch arguments for it, such as '-processPolicy onDemand'")
    parser.add_argument("--cefswift-name", default="cefswift", help="its name in the results (default cefswift)")
    parser.add_argument("--chrome", default="/Applications/Google Chrome.app",
                        help="Google Chrome or Chrome for Testing")
    parser.add_argument("--browsers", help="comma-separated names to measure (default: every one found)")
    parser.add_argument("--runs", type=int, default=3, help="runs of each tab count (default 3)")
    parser.add_argument("--launch-runs", type=int, default=5, help="runs of each launch kind (default 5)")
    parser.add_argument("--tabs", default="1,10,16", help="tab counts (default 1,10,16)")
    parser.add_argument("--settle", type=float, default=20, help="seconds before reading memory (default 20)")
    parser.add_argument("--cpu-window", type=float, default=30, help="seconds of CPU measured (default 30)")
    parser.add_argument("--timeout", type=float, default=90)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--max-load", type=float,
                        help="before each run, wait until the 1-minute load average is below this")
    parser.add_argument("--quiet-timeout", type=float, default=600,
                        help="longest wait for --max-load, in seconds (default 600)")
    parser.add_argument("--purge", action="store_true", help="sudo purge before each first-launch run")
    parser.add_argument("--size-only", action="append", default=[], metavar="NAME=APP",
                        help="also report this app's size, without running it (repeatable)")
    parser.add_argument("--json", type=pathlib.Path, help="write every measurement to this file")
    parser.add_argument("--timers", action="store_true",
                        help="pages keep running timers after load (pages.TIMER_SCRIPT)")
    options = parser.parse_args()
    if options.timers:
        PAGE_CACHE.update({index: pages.page(index, timers=True).encode() for index in range(1, pages.COUNT + 1)})

    QUIET["max_load"], QUIET["timeout"] = options.max_load, options.quiet_timeout
    # Stopped with SIGTERM, still stop caffeinate and the server.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    browsers, skipped = find_browsers(options)
    results = {"machine": machine(), "options": {key: str(value) for key, value in vars(options).items()},
               "browsers": {name: {"skipped": reason} for name, reason in skipped.items()}}
    print(json.dumps(results["machine"]), flush=True)
    for entry in options.size_only:
        name, _, path = entry.partition("=")
        app = pathlib.Path(path)
        _, info = bundle_executable(app)
        allocated, logical = bundle_size(app)
        results["browsers"][name] = {"version": info.get("CFBundleShortVersionString", "?"), "app": str(app),
                                     "size": {"allocated": allocated, "logical": logical}, "size_only": True}
    beacons = Beacons()
    server = serve(options.port, beacons)
    caffeinate = subprocess.Popen(["caffeinate", "-d", "-i"])
    scratch = pathlib.Path(tempfile.mkdtemp(prefix="cefswift-bench-"))
    try:
        for browser in browsers:
            print(f"== {browser.name} {browser.version} ({browser.app})", flush=True)
            allocated, logical = bundle_size(browser.app)
            result = {"version": browser.version, "app": str(browser.app),
                      "size": {"allocated": allocated, "logical": logical},
                      "launch": {"first": [], "relaunch": [], "first_load_average": [],
                                 "relaunch_load_average": []}, "tabs": {}}
            results["browsers"][browser.name] = result
            try:
                # The first launch after a build or download includes
                # macOS's signature check: discarded.
                measure_launch(browser, beacons, options.port, scratch / f"{browser.name}-warmup", options.timeout)
                if browser.has_profiles:
                    for index in range(options.launch_runs):
                        if options.purge:
                            subprocess.run(["sudo", "purge"], check=False)
                        profile = scratch / f"{browser.name}-first-{index}"
                        result["launch"]["first"].append(
                            measure_launch(browser, beacons, options.port, profile, options.timeout,
                                           result["launch"]["first_load_average"]))
                        shutil.rmtree(profile, ignore_errors=True)
                        print(f"   first launch: {result['launch']['first'][-1]:.0f} ms", flush=True)
                profile = scratch / f"{browser.name}-profile"
                measure_launch(browser, beacons, options.port, profile, options.timeout)
                for _ in range(options.launch_runs):
                    result["launch"]["relaunch"].append(
                        measure_launch(browser, beacons, options.port, profile, options.timeout,
                                       result["launch"]["relaunch_load_average"]))
                    print(f"   relaunch: {result['launch']['relaunch'][-1]:.0f} ms", flush=True)
                for count in [int(value) for value in options.tabs.split(",")]:
                    runs = result["tabs"].setdefault(str(count), [])
                    for _ in range(options.runs):
                        # A run in which not every tab loaded measures
                        # something else: it is kept apart and run again,
                        # twice at most.
                        for _attempt in range(3):
                            run = measure_tabs(browser, beacons, options.port, profile, count, options)
                            if run["loaded"] == count:
                                break
                            result.setdefault("incomplete", []).append(run)
                            print(f"   {count} tabs: only {run['loaded']} loaded; again", flush=True)
                        runs.append(run)
                        text = (f"   {count} tabs: {run['loaded']} loaded, {run['idle']['total'] / MIB:.0f} MiB "
                                f"in {len(run['idle']['processes'])} processes, CPU {run['cpu_percent']:.1f} %")
                        if "after_discard" in run:
                            text += (f"; discarded {run['discarded']}: "
                                     f"{run['after_discard']['total'] / MIB:.0f} MiB")
                        print(text, flush=True)
            except Exception as error:  # noqa: BLE001 - recorded, and the next browser runs
                result["error"] = str(error)
                print(f"   error: {error}", flush=True)
            if options.json:
                options.json.write_text(json.dumps(results, indent=1))
    finally:
        caffeinate.terminate()
        server.shutdown()
        shutil.rmtree(scratch, ignore_errors=True)
    print()
    print(summarize(results))
    print()
    print(per_process(results))
    if options.json:
        options.json.write_text(json.dumps(results, indent=1))


if __name__ == "__main__":
    main()
