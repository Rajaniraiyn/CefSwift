#!/usr/bin/env python3
"""Measures what a person notices while a browser works: frame pacing,
timer lateness, input latency, scrolling and resizing, beside the CPU and
the wake-ups that work costs. Chromium-based browsers only (the CefSwift
Browser example and Chrome or Chrome for Testing), through the DevTools
protocol.

    Scripts/bench/ux.py --cefswift Examples/dist/Browser.app \\
        --chrome "/path/Google Chrome for Testing.app" --json ux.json

Each run starts the browser on a new profile (as bench.py does) with a
measuring page in front (`ux.localhost`) and, with `--background N`
(default 15), N of bench.py's pages behind it running pages.TIMER_SCRIPT,
so the main thread is busy the way bench.py --timers makes it busy. The
measuring page changes its title every 50 ms as those pages do (`--quiet`
leaves the title and the background pages out). Once every page has
loaded and `--settle` seconds have passed:

1. CPU (`cpu`): user and system time of the browser process and of all
   its processes over `--cpu-window` seconds, as a percentage of a core,
   and the browser process's wake-ups (`proc_pid_rusage`: package idle
   and interrupt wake-ups) a second.
2. Frame pacing (`raf`): requestAnimationFrame timestamps in the front
   page for 5 s; a frame is dropped when an interval is more than 1.5
   times the display's (the median interval).
3. Timer lateness (`timers`): `setTimeout` with delays of 0, 4, 16 and
   100 ms, 25 each, every one started from a message event so Chromium's
   nesting clamp does not apply; lateness is the time after the delay it
   ran.
4. Input (`input`): 60 key presses sent with `Input.dispatchKeyEvent`,
   50 ms apart. `roundtrip` is the protocol call's own time (the browser
   process's main thread forwards the event, the renderer handles it and
   acknowledges it through that thread again); `to_frame` is from the
   event's timestamp (taken on the browser's main thread) to the start of
   the frame that shows the page's response.
5. Scrolling (`scroll`): `Input.synthesizeScrollGesture`, 3000 px down at
   2000 px/s and back, with frame pacing as in 2.
6. Resizing (`resize`): the window resized 30 times, 16 ms apart, through
   `Browser.setWindowBounds`, with frame pacing as in 2.

Every browser runs `--runs` times, alternating, and the summary gives
medians. Input goes through the DevTools protocol, not the window server:
the measurement covers the browser's main thread, its message loop, the
renderer and the frame, not AppKit's event dispatch.
"""

import argparse
import http.server
import json
import os
import pathlib
import shutil
import signal
import socket
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import traceback
import urllib.request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import bench  # noqa: E402
import pages  # noqa: E402

UX_PAGE = """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>ux</title>
<style>
body { font: 15px system-ui; margin: 0; }
#box { position: fixed; top: 8px; right: 8px; width: 120px; height: 40px; background: hsl(0 70% 60%); }
#out { position: fixed; top: 56px; right: 8px; font: 13px ui-monospace, monospace; background: #fff; }
.row { height: 60px; border-bottom: 1px solid #ddd; padding: 8px 16px; }
</style></head><body>
<div id="box"></div><div id="out">ready</div>
<div id="rows"></div>
<script>
(function () {
  var rows = document.getElementById('rows');
  for (var i = 0; i < 400; i++) {
    var d = document.createElement('div'); d.className = 'row';
    d.textContent = 'Row ' + i + ' of the measuring page, long enough to scroll through.';
    rows.appendChild(d);
  }
  window.ux = {};
  if (location.search.indexOf('quiet') < 0) {
    var tick = 0;
    setInterval(function () { document.title = 'ux (' + (++tick % 10) + ')'; }, 50);
  }
  // requestAnimationFrame timestamps for `ms` milliseconds.
  ux.frames = function (ms) {
    return new Promise(function (resolve) {
      var times = [], start = performance.now();
      (function frame(t) { times.push(t); if (t - start < ms) requestAnimationFrame(frame); else resolve(times); })(start);
      // A page that draws no frames answers too.
      setTimeout(function () { resolve(times); }, ms + 2000);
    });
  };
  ux.recording = null;
  ux.startFrames = function () {
    var times = [];
    ux.recording = times;
    (function frame(t) { if (ux.recording === times) { times.push(t); requestAnimationFrame(frame); } })(performance.now());
  };
  ux.stopFrames = function () { var times = ux.recording; ux.recording = null; return times; };
  // setTimeout lateness, each timer started from a message event (no nesting clamp).
  ux.timers = function (delays, count) {
    return new Promise(function (resolve) {
      var channel = new MessageChannel(), queue = [], result = {};
      delays.forEach(function (d) { result[d] = []; for (var i = 0; i < count; i++) queue.push(d); });
      channel.port1.onmessage = function () {
        if (!queue.length) { resolve(result); return; }
        var d = queue.shift(), start = performance.now();
        setTimeout(function () { result[d].push(performance.now() - start - d); channel.port2.postMessage(0); }, d);
      };
      channel.port2.postMessage(0);
    });
  };
  // Key presses: from the event's timestamp to the frame showing the response.
  ux.keys = [];
  var box = document.getElementById('box'), out = document.getElementById('out'), hue = 0;
  window.addEventListener('keydown', function (e) {
    var stamp = e.timeStamp, handled = performance.now();
    hue = (hue + 37) % 360;
    box.style.background = 'hsl(' + hue + ' 70% 60%)';
    out.textContent = 'key ' + ux.keys.length;
    requestAnimationFrame(function () { ux.keys.push({handler: handled - stamp, frame: performance.now() - stamp}); });
  });
})();
</script></body></html>
"""


def serve(port, beacons):
    """bench.py's pages on pN.localhost, the measuring page on ux.localhost."""
    ux = UX_PAGE.encode()

    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *_):
            pass

        def do_GET(self):
            host = (self.headers.get("Host") or "").split(":")[0]
            body = None
            if host == "ux.localhost":
                body = ux
            elif host.startswith("p") and host.endswith(".localhost") and host[1:-10].isdigit():
                body = TIMER_PAGES.get(int(host[1:-10]))
            if body is None or self.path.split("?")[0] != "/":
                self.send_response(404)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            length = int(self.headers.get("Content-Length") or 0)
            try:
                beacons.add(json.loads(self.rfile.read(length)))
            except ValueError:
                pass
            self.send_response(204)
            self.send_header("Content-Length", "0")
            self.end_headers()

    class Server(http.server.ThreadingHTTPServer):
        address_family = socket.AF_INET6
        daemon_threads = True

        def server_bind(self):
            self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
            super().server_bind()

    server = Server(("::", port), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


TIMER_PAGES = {index: pages.page(index, timers=True).encode() for index in range(1, pages.COUNT + 1)}


def wakeups(pid):
    info = bench.RusageInfoV2()
    if bench.libc.proc_pid_rusage(pid, 2, bench.ctypes.byref(info)) != 0:
        return None
    return info.pkg_idle_wkups + info.interrupt_wkups


def page_session(port, url_prefix, timeout=30):
    """A DevTools connection attached to the page whose address starts with `url_prefix`."""
    deadline = time.time() + timeout
    while True:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list", timeout=10) as response:
            listed = json.load(response)
        target = next((entry for entry in listed if entry.get("type") == "page"
                       and entry.get("url", "").startswith(url_prefix)), None)
        if target or time.time() > deadline:
            break
        time.sleep(0.3)
    if not target:
        raise RuntimeError(f"no page at {url_prefix}")
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/version", timeout=10) as response:
        connection = bench.WebSocket(json.load(response)["webSocketDebuggerUrl"])
    session = connection.call("Target.attachToTarget", {"targetId": target["id"], "flatten": True})["sessionId"]
    return connection, session, target["id"]


def evaluate(connection, session, expression):
    result = connection.call("Runtime.evaluate", {"expression": expression, "awaitPromise": True,
                                                  "returnByValue": True}, session=session)
    if "exceptionDetails" in result:
        raise RuntimeError(result["exceptionDetails"].get("exception", {}).get("description", "?"))
    return result["result"].get("value")


def pacing(times):
    """Frame intervals in ms: median, 99th percentile, dropped frames."""
    intervals = [b - a for a, b in zip(times, times[1:])]
    if len(intervals) < 3:
        return {"frames": len(times)}
    period = statistics.median(intervals)
    # A late frame stands for the frames it replaced.
    dropped = sum(max(0, round(value / period) - 1) for value in intervals if value > 1.5 * period)
    ordered = sorted(intervals)
    return {"frames": len(times), "period_ms": round(period, 2),
            "p99_ms": round(ordered[min(len(ordered) - 1, int(len(ordered) * 0.99))], 2),
            "max_ms": round(ordered[-1], 2), "dropped": dropped,
            "dropped_percent": round(dropped / (dropped + len(intervals)) * 100, 2)}


def percentiles(values):
    ordered = sorted(values)
    if not ordered:
        return {}
    return {"median": round(statistics.median(ordered), 3),
            "p95": round(ordered[min(len(ordered) - 1, int(len(ordered) * 0.95))], 3),
            "max": round(ordered[-1], 3)}


def measure(browser, port, profile, options, beacons):
    load = bench.wait_until_quiet()
    run = bench.run_id(browser, "ux")
    count = 0 if options.quiet else options.background
    background = [pages.url(index, port, run) for index in range(1, count + 1)]
    front = f"http://ux.localhost:{port}/?{run}" + ("&quiet" if options.quiet else "")
    started, main = browser.open([front, *background], profile, True)
    result = {"load_average": load}
    try:
        browser.show_each_tab(profile, [front, *background])
        loads = bench.wait_for(beacons, run, len(background), "load", options.timeout)
        # Under load, Chrome can leave a tab it was shown for a second
        # unloaded; show them again, so every browser runs every page.
        for _ in range(3):
            if len({entry["page"] for entry in loads}) >= len(background):
                break
            browser.show_each_tab(profile, [front, *background])
            loads = bench.wait_for(beacons, run, len(background), "load", 30)
        result["loaded"] = len({entry["page"] for entry in loads})
        devtools = bench.devtools_port(profile)
        connection, session, target = page_session(devtools, f"http://ux.localhost:{port}/")
        # The measuring page in front again.
        # The CefSwift browser selects each tab it opens, until a moment
        # after the last has loaded: in front again, and drawing.
        for _ in range(10):
            connection.call("Target.activateTarget", {"targetId": target})
            time.sleep(2)
            if (evaluate(connection, session, "document.visibilityState") == "visible"
                    and len(evaluate(connection, session, "ux.frames(300)")) > 5):
                break
        else:
            raise RuntimeError("the measuring page is not in front")
        time.sleep(options.settle)

        processes = bench.browser_processes(main)
        before = {pid: bench.cpu_seconds(pid) for pid in processes}
        wake_before = wakeups(main)
        time.sleep(options.cpu_window)
        after = {pid: bench.cpu_seconds(pid) for pid in bench.browser_processes(main)}
        wake_after = wakeups(main)
        total = sum((now or 0) - (before.get(pid) or 0) for pid, now in after.items() if now is not None)
        result["cpu"] = {"browser_percent": round(((after.get(main) or 0) - (before.get(main) or 0))
                                                  / options.cpu_window * 100, 2),
                         "all_percent": round(total / options.cpu_window * 100, 2),
                         "browser_wakeups_per_s": round((wake_after - wake_before) / options.cpu_window, 1)}

        result["raf"] = pacing(evaluate(connection, session, "ux.frames(5000)"))
        timers = evaluate(connection, session, "ux.timers([0, 4, 16, 100], 25)")
        result["timers"] = {delay: percentiles(values) for delay, values in timers.items()}

        roundtrips = []
        for index in range(60):
            begin = time.perf_counter()
            connection.call("Input.dispatchKeyEvent", {"type": "keyDown", "key": "a", "code": "KeyA",
                                                       "windowsVirtualKeyCode": 65, "text": "a"}, session=session)
            roundtrips.append((time.perf_counter() - begin) * 1000)
            connection.call("Input.dispatchKeyEvent", {"type": "keyUp", "key": "a", "code": "KeyA",
                                                       "windowsVirtualKeyCode": 65}, session=session)
            time.sleep(0.05)
        time.sleep(0.3)
        keys = evaluate(connection, session, "ux.keys")
        result["input"] = {"roundtrip_ms": percentiles(roundtrips),
                           "to_handler_ms": percentiles([key["handler"] for key in keys]),
                           "to_frame_ms": percentiles([key["frame"] for key in keys]), "count": len(keys)}

        evaluate(connection, session, "ux.startFrames()")
        try:
            connection.call("Input.synthesizeScrollGesture", {"x": 300, "y": 300, "yDistance": -3000, "speed": 2000,
                                                              "gestureSourceType": "mouse"}, session=session)
            connection.call("Input.synthesizeScrollGesture", {"x": 300, "y": 300, "yDistance": 3000, "speed": 2000,
                                                              "gestureSourceType": "mouse"}, session=session)
            result["scroll"] = pacing(evaluate(connection, session, "ux.stopFrames()"))
        except RuntimeError as error:
            result["scroll"] = {"error": str(error)}

        try:
            window = connection.call("Browser.getWindowForTarget", {"targetId": target})
            bounds = window["bounds"]
            evaluate(connection, session, "ux.startFrames()")
            for step in range(30):
                width = bounds["width"] - (step % 15) * 12 if step < 15 else bounds["width"] - (30 - step) * 12
                connection.call("Browser.setWindowBounds", {"windowId": window["windowId"],
                                                            "bounds": {"width": int(width)}})
                time.sleep(0.016)
            connection.call("Browser.setWindowBounds", {"windowId": window["windowId"],
                                                        "bounds": {"width": bounds["width"]}})
            time.sleep(0.2)
            result["resize"] = pacing(evaluate(connection, session, "ux.stopFrames()"))
        except RuntimeError as error:
            result["resize"] = {"error": str(error)}
    finally:
        browser.quit(main)
    return result


def summarize(results):
    lines = ["| | " + " | ".join(results) + " |", "|---|" + "---|" * len(results)]

    def row(label, get):
        cells = []
        for runs in results.values():
            values = [value for value in (get(run) for run in runs) if value is not None]
            cells.append(f"{statistics.median(values):.2f}" if values else "–")
        lines.append(f"| {label} | " + " | ".join(cells) + " |")

    def dig(*keys):
        def get(run):
            value = run
            for key in keys:
                if not isinstance(value, dict) or key not in value:
                    return None
                value = value[key]
            return value
        return get

    row("Browser process CPU, %", dig("cpu", "browser_percent"))
    row("All processes CPU, %", dig("cpu", "all_percent"))
    row("Browser wake-ups / s", dig("cpu", "browser_wakeups_per_s"))
    row("rAF period, ms", dig("raf", "period_ms"))
    row("rAF dropped, %", dig("raf", "dropped_percent"))
    row("rAF p99 interval, ms", dig("raf", "p99_ms"))
    for delay in ("0", "4", "16", "100"):
        row(f"setTimeout({delay}) late, median ms", dig("timers", delay, "median"))
        row(f"setTimeout({delay}) late, p95 ms", dig("timers", delay, "p95"))
    row("Key round trip, median ms", dig("input", "roundtrip_ms", "median"))
    row("Key round trip, p95 ms", dig("input", "roundtrip_ms", "p95"))
    row("Key to handler, median ms", dig("input", "to_handler_ms", "median"))
    row("Key to frame, median ms", dig("input", "to_frame_ms", "median"))
    row("Key to frame, p95 ms", dig("input", "to_frame_ms", "p95"))
    row("Scroll dropped, %", dig("scroll", "dropped_percent"))
    row("Scroll p99 interval, ms", dig("scroll", "p99_ms"))
    row("Resize dropped, %", dig("resize", "dropped_percent"))
    row("Resize p99 interval, ms", dig("resize", "p99_ms"))
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cefswift", action="append", default=[], metavar="[NAME=]APP",
                        help="a bundled Browser example (repeatable; NAME defaults to cefswift)")
    parser.add_argument("--cefswift-args", action="append", default=[], metavar="NAME=ARGS",
                        help="more launch arguments for the CefSwift browser NAME")
    parser.add_argument("--chrome", help="Google Chrome or Chrome for Testing")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--background", type=int, default=15, help="timer pages behind the measuring page")
    parser.add_argument("--quiet", action="store_true", help="the measuring page alone, its title unchanging")
    parser.add_argument("--settle", type=float, default=15)
    parser.add_argument("--cpu-window", type=float, default=20)
    parser.add_argument("--timeout", type=float, default=90)
    parser.add_argument("--port", type=int, default=8766)
    parser.add_argument("--max-load", type=float)
    parser.add_argument("--quiet-timeout", type=float, default=300)
    parser.add_argument("--json", type=pathlib.Path)
    options = parser.parse_args()
    bench.QUIET["max_load"], bench.QUIET["timeout"] = options.max_load, options.quiet_timeout
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))

    extra = dict(entry.split("=", 1) for entry in options.cefswift_args)
    browsers = []
    for entry in options.cefswift:
        name, _, path = entry.rpartition("=")
        name = name or "cefswift"
        browsers.append(bench.CefSwift(name, path, extra.get(name, "").split()))
    if options.chrome:
        browsers.append(bench.Chromium("chrome", options.chrome))
    beacons = bench.Beacons()
    server = serve(options.port, beacons)
    caffeinate = subprocess.Popen(["caffeinate", "-d", "-i"])
    scratch = pathlib.Path(tempfile.mkdtemp(prefix="cefswift-ux-"))
    results = {"machine": bench.machine(), "options": {key: str(value) for key, value in vars(options).items()},
               "browsers": {browser.name: [] for browser in browsers}}
    try:
        for run in range(options.runs):
            for browser in browsers:
                profile = scratch / f"{browser.name}-{run}"
                try:
                    measured = measure(browser, options.port, profile, options, beacons)
                except Exception as error:  # noqa: BLE001 - recorded; the next run goes on
                    measured = {"error": traceback.format_exc()}
                shutil.rmtree(profile, ignore_errors=True)
                results["browsers"][browser.name].append(measured)
                print(f"{browser.name} run {run + 1}: {json.dumps(measured)}", flush=True)
                if options.json:
                    options.json.write_text(json.dumps(results, indent=1))
    finally:
        caffeinate.terminate()
        server.shutdown()
        shutil.rmtree(scratch, ignore_errors=True)
    print()
    print(summarize(results["browsers"]))


if __name__ == "__main__":
    main()
