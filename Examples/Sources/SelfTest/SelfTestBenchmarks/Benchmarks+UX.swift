import AppKit
import CefKit
import CefSwiftUI
import OwnWindowCapture
import SelfTestGraphics
import SelfTestKit

/// `ux`: what a person sees of a windowed page, for comparing a setting
/// against its absence: animation-frame pacing, timer lateness, a click's
/// time to its handler and to the frame after, a title's time to
/// `CefPage.title`, switching between pages that were hidden (time to the
/// page's colour on screen, and pictures of the canvas meanwhile), and
/// white edges during a spring resize. The settings come from the
/// environment (`SELFTEST_SAVED_FRAMES`, `SELFTEST_DISABLE_FEATURES`,
/// `SELFTEST_ENABLE_FEATURES`, `SELFTEST_ENERGY=disabled`).
extension Benchmarks {
    static func ux() async {
        if ProcessInfo.processInfo.environment["SELFTEST_ENERGY"] == "disabled" {
            CefRuntime.shared.energyPolicy = .disabled
        }
        // Past the message pump's start-up period, so it runs as it would
        // in an app that has been open a while.
        let sinceStart = ContinuousClock.now - SelfTest.started
        if sinceStart < .seconds(11) { try? await Task.sleep(for: .seconds(11) - sinceStart) }
        await uxPage()
        await uxTabSwitch()
        await uxResize()
    }

    static let uxPageHTML = """
        <title>ux</title>
        <style>html{color-scheme:light;background:rgb(0,170,80)}body{margin:0;font:20px sans-serif}</style>
        <div id=d>0</div>
        <script>
        window.__clicks = [];
        addEventListener('mousedown', e => {
          const handler = performance.now() - e.timeStamp;
          requestAnimationFrame(t => { window.__clicks.push([handler, performance.now() - e.timeStamp]); });
        });
        window.__raf = (ms) => new Promise(done => {
          const times = [];
          const start = performance.now();
          function frame(t) {
            times.push(t);
            document.getElementById('d').textContent = times.length;
            if (t - start < ms) requestAnimationFrame(frame); else done(times);
          }
          requestAnimationFrame(frame);
        });
        window.__timeouts = (n, delay) => new Promise(done => {
          const late = [];
          function next() {
            if (late.length === n) return done(late);
            const set = performance.now();
            setTimeout(() => { late.push(performance.now() - set - delay); next(); }, delay);
          }
          next();
        });
        </script>
        """

    private static func stats(_ values: [Double]) -> String {
        guard !values.isEmpty else { return "none" }
        let sorted = values.sorted()
        func at(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * q))] }
        return String(format: "median %.1f, p90 %.1f, max %.1f ms (n %d)", at(0.5), at(0.9), sorted.last ?? 0, sorted.count)
    }

    private static func uxPage() async {
        let page = CefPage(url: URL(string: "data:text/html," + uxPageHTML.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)!)
        let view = SelfTest.hostWindowed(page)
        defer { page.close(force: true); view.removeFromSuperview() }
        guard await SelfTest.loaded(page, title: "ux") else { return print("bench error: ux page did not load") }
        try? await Task.sleep(for: .seconds(1))

        // Animation frames for 3 s.
        let times = (try? await page.evaluateJavaScript("__raf(3000)", as: [Double].self)) ?? []
        let intervals = zip(times.dropFirst(), times).map { $0 - $1 }
        let typical = intervals.sorted().dropFirst(intervals.count / 2).first ?? 16.7
        let long = intervals.filter { $0 > typical * 1.5 }.count
        print("bench ux raf: \(stats(intervals)); long frames \(long) of \(intervals.count)")

        // Timers.
        print("bench ux timeout 10 ms: lateness \(stats((try? await page.evaluateJavaScript("__timeouts(40, 10)", as: [Double].self)) ?? []))")

        // Clicks, each after a quiet second, as a person clicks.
        guard let window = view.window else { return }
        let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(1000))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    window.sendEvent(event)
                }
            }
        }
        try? await Task.sleep(for: .milliseconds(300))
        let clicks = (try? await page.evaluateJavaScript("__clicks", as: [[Double]].self)) ?? []
        print("bench ux click to handler: \(stats(clicks.compactMap { $0.first }))")
        print("bench ux click to next frame: \(stats(clicks.compactMap { $0.last }))")

        // Titles, each after a quiet second.
        var titleDelays: [Double] = []
        for i in 0..<15 {
            try? await Task.sleep(for: .milliseconds(1000))
            let wanted = "t\(i)"
            let set = ContinuousClock.now
            _ = try? await page.evaluateJavaScript("document.title = '\(wanted)'; 0")
            // The script's own round trip is in this, as in an app's.
            let seen = await SelfTest.waitUntil(timeout: .seconds(2)) { page.title == wanted }
            if seen { titleDelays.append(Double((ContinuousClock.now - set).components.attoseconds) / 1e15) }
        }
        print("bench ux title (round trip of the script included): \(stats(titleDelays))")
    }

    /// Eight pages, one shown at a time, each shown again after the other
    /// seven: the oldest hidden page each time.
    private static func uxTabSwitch() async {
        let count = 8
        var pages: [CefPage] = []
        var views: [CefWindowedPageView] = []
        defer {
            pages.forEach { $0.close(force: true) }
            views.forEach { $0.removeFromSuperview() }
        }
        // Colours as images: Chromium fills what it has no frame for with
        // the background color, white here, as on most pages.
        let colours = [(200, 40, 40), (40, 160, 60), (40, 60, 200), (200, 160, 30),
                       (150, 40, 170), (30, 150, 160), (210, 100, 30), (90, 90, 90)]
        for i in 0..<count {
            let (r, g, b) = colours[i]
            let html = "<title>tab\(i)</title><style>html{color-scheme:light;height:100vh;"
                + "background:linear-gradient(rgb(\(r),\(g),\(b)),rgb(\(r),\(g),\(b)))}</style>"
                + "<script>document.addEventListener('visibilitychange',()=>{if(!document.hidden)"
                + "requestAnimationFrame(()=>{window.__shown=Date.now()})})</script>"
            let page = CefPage(url: URL(string: "data:text/html," + html.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)!)
            let view = SelfTest.hostWindowed(page)
            pages.append(page)
            views.append(view)
            guard await SelfTest.loaded(page, title: "tab\(i)") else { return print("bench error: tab \(i) did not load") }
            try? await Task.sleep(for: .milliseconds(300))
            if i < count - 1 { view.isHidden = true }
        }
        guard let window = views.first?.window, window.windowNumber > 0 else { return }
        var delays: [Double] = []
        var frameDelays: [Double] = []
        var canvasPictures = 0
        var whitePictures = 0
        var shown = count - 1
        for round in 0..<3 {
            for next in 0..<count {
                try? await Task.sleep(for: .milliseconds(700))
                let colour = colours[next]
                _ = try? await pages[next].evaluateJavaScript("window.__shown = 0")
                let pictures = UXPictureWatch(window: CGWindowID(window.windowNumber), view: views[next], colour: colour)
                await pictures.start()
                views[shown].isHidden = true
                let switched = Date().timeIntervalSince1970 * 1000
                views[next].isHidden = false
                shown = next
                let result = await pictures.waitForColour(timeout: 2)
                let frame = (try? await pages[next].evaluateJavaScript("window.__shown", as: Double.self)) ?? 0
                if round > 0 {
                    delays.append(result.milliseconds)
                    if frame > 0 { frameDelays.append(frame - switched) }
                    canvasPictures += result.otherPictures
                    whitePictures += result.whitePictures
                }
            }
        }
        print("bench ux tab switch (each to the page hidden longest, \(count) pages): to the page's first animation frame \(stats(frameDelays)); to the page on screen \(stats(delays)); pictures before it \(canvasPictures), of them white \(whitePictures)")
    }

    private static func uxResize() async {
        guard let stage = await ResizeEdgeStage(.windowed, anchor: .topLeading) else { return print("bench error: resize stage") }
        defer { stage.close() }
        var tally = ResizeEdgeTally()
        for _ in 0..<5 { if let more = await stage.measure() { tally.add(more) } }
        print("bench ux resize (windowed spring): \(tally.summary)")
    }
}

/// Frames of a window until a view's centre shows a colour.
final class UXPictureWatch: @unchecked Sendable {
    private let window: CGWindowID
    private let point: (x: Int, y: Int)
    private let colour: (Int, Int, Int)
    private let lock = NSLock()
    private var film: OwnWindowCapture.Film?
    private var armed: TimeInterval?
    private var others = 0
    private var whites = 0
    private var shownAt: TimeInterval?

    @MainActor
    init(window: CGWindowID, view: NSView, colour: (Int, Int, Int)) {
        self.window = window
        let scale = view.window?.backingScaleFactor ?? 2
        let rect = view.convert(view.bounds, to: nil)
        let height = view.window?.frame.height ?? 0
        point = (Int(rect.midX * scale), Int((height - rect.midY) * scale))
        self.colour = colour
    }

    /// Starts filming the window; frames count once ``waitForColour(timeout:)``
    /// begins.
    package func start() async {
        let point = point, colour = colour
        film = try? await OwnWindowCapture.Film.start(windowNumber: Int(window)) { [self] image in
            guard let pixel = ResizeEdgeCapture.pixel(of: image, x: point.x, y: point.y) else { return }
            let now = ProcessInfo.processInfo.systemUptime
            lock.withLock {
                guard armed != nil, shownAt == nil else { return }
                // Colour management moves values a little.
                if abs(pixel.0 - colour.0) < 40 && abs(pixel.1 - colour.1) < 40 && abs(pixel.2 - colour.2) < 40 {
                    shownAt = now
                } else {
                    others += 1
                    if pixel.0 > 235 && pixel.1 > 235 && pixel.2 > 235 { whites += 1 }
                }
            }
        }
    }

    /// Milliseconds until the colour showed, and frames before that.
    func waitForColour(timeout: TimeInterval) async -> (milliseconds: Double, otherPictures: Int, whitePictures: Int) {
        let start = ProcessInfo.processInfo.systemUptime
        lock.withLock { armed = start }
        while ProcessInfo.processInfo.systemUptime - start < timeout, lock.withLock({ shownAt == nil }) {
            try? await Task.sleep(for: .milliseconds(2))
        }
        await film?.stop()
        film = nil
        return lock.withLock {
            (((shownAt ?? start + timeout) - start) * 1000, others, whites)
        }
    }
}
