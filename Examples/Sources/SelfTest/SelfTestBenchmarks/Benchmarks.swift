import AppKit
@_spi(Testing) import CefKit
import CefSwiftUI
import Darwin
import SelfTestGraphics
import SelfTestKit

/// `-benchmark <name>`: instead of the checks, runs one measurement and
/// prints `bench …` lines. Run it under the GUI lock, one at a time.
///
/// - `requests`: 500 small responses and one 200 MB response through a
///   scheme handler, with a request filter on every request.
/// - `filters`: 500 small requests of a page with no request filter, a
///   profile filter that wants every request, and one whose hosts no
///   request matches, alternating.
/// - `lifecycle`: CPU use of an animated page in each host and state.
/// - `frames`: offscreen animation frames, pacing, input latency and CPU.
/// - `compositor`: what `CefOffscreenPageView` presents, at three sizes.
/// - `animation`: pages under SwiftUI and AppKit animations, per host.
/// - `ux`: pacing, timers, clicks, titles, page switches and resize edges
///   of a windowed page, for comparing settings.
/// - `services`: latency, cost and load behaviour of the service-host calls.
/// - `chromiumTimers`: how late Chromium's own main-thread timers run.
@MainActor
package enum Benchmarks {
    package static var requested: String? { UserDefaults.standard.string(forKey: "benchmark") }

    package static func run(_ name: String) async {
        switch name {
        case "requests": await requests()
        case "filters": await requestFilters()
        case "rewrite": await responseRewriting()
        case "lifecycle": await lifecycleCPU()
        case "visibility": await windowedVisibility()
        case "probes": await probes()
        case "frames": await frames()
        case "compositor": await compositor()
        case "animation": await animation()
        case "ux": await ux()
        case "services": await services()
        case "chromiumTimers": await chromiumTimers()
        case "bridge", "evaluate", "codec", "axingest", "devtools": await transport(name)
        default: print("bench error: unknown benchmark \(name)")
        }
    }

    // MARK: Requests

    /// What a profile's request filter costs a page's requests: none, one
    /// that decides every request, and one whose declarative match rules
    /// every request out before Swift runs.
    static func requestFilters() async {
        let kinds = ["none", "every", "miss"]
        for run in 1...(4 * kinds.count) {
            let kind = kinds[(run - 1) % kinds.count]
            let profile = CefProfile.incognito()
            switch kind {
            case "every": profile.requestFilter = CefRequestFilter { _ in .allow }
            case "miss": profile.requestFilter = CefRequestFilter(hosts: ["nothing.example"]) { _ in .block }
            default: break
            }
            var configuration = CefPage.Configuration()
            configuration.profile = profile
            let page = CefPage(url: URL(string: "selftest://bench/page.html?big=/small/end")!, configuration: configuration)
            let view = CefWindowedPageView(page: page)
            view.frame = SelfTest.window.contentView!.bounds
            let meter = MainThreadMeter()
            CefDiagnostics.isEnabled = true
            CefDiagnostics.reset()
            meter.start()
            SelfTest.window.contentView!.addSubview(view)
            _ = await SelfTest.waitUntil(timeout: .seconds(60)) { page.title.hasPrefix("done") }
            meter.stop()
            let match = CefDiagnostics.counter(.requestFilterMatch)
            let overhead = CefDiagnostics.counter(.requestFilterOverhead)
            let filter = CefDiagnostics.counter(.requestFilter)
            print(String(
                format: "bench filters run %d (%@): %@; main thread %.0f ms; match %.2f µs each (%d); around the filter %.2f µs each (%d); filter %.2f µs each (%d)",
                run, kind, page.title, meter.busy.benchMilliseconds, match.microsecondsEach, match.count,
                overhead.microsecondsEach, overhead.count, filter.microsecondsEach, filter.count))
            page.close(force: true)
            _ = await SelfTest.waitUntil { page.state == .closed }
            view.removeFromSuperview()
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// What rewriting response bodies costs a page: a 64 MB response and
    /// 200 small ones fetched from the local server, with no filter, a
    /// filter that decides `.allow`, a rewriter that declines (`nil`), one
    /// that passes the large body through (past `maximumLength`), and one
    /// that rewrites every body whole (returning it unchanged).
    static func responseRewriting() async {
        guard let server = try? await LocalServer.start() else { return print("bench error: no server") }
        defer { server.stop() }
        let base = "http://127.0.0.1:\(server.port)"
        let kinds = ["none", "allow", "declined", "passthrough", "rewrite"]
        for run in 1...(3 * kinds.count) {
            let kind = kinds[(run - 1) % kinds.count]
            var configuration = CefPage.Configuration()
            configuration.profile = CefProfile.incognito()
            switch kind {
            case "allow": configuration.requestFilter = CefRequestFilter { _ in .allow }
            case "declined":
                configuration.requestFilter = CefRequestFilter { _ in .rewriteResponse(CefResponseRewriter { _ in nil }) }
            case "passthrough":
                configuration.requestFilter = CefRequestFilter { _ in
                    .rewriteResponse(CefResponseRewriter(maximumLength: 1 << 20) { _ in { $0 } })
                }
            case "rewrite":
                configuration.requestFilter = CefRequestFilter { _ in
                    .rewriteResponse(CefResponseRewriter(maximumLength: 128 << 20) { _ in { $0 } })
                }
            default: break
            }
            let page = CefPage(url: URL(string: "\(base)/page")!, configuration: configuration)
            let view = CefWindowedPageView(page: page)
            view.frame = SelfTest.window.contentView!.bounds
            SelfTest.window.contentView!.addSubview(view)
            _ = await SelfTest.loaded(page)
            let memory = MemorySampler()
            let cpu = ProcessCPU.sample()
            memory.start()
            let large = (try? await page.evaluateJavaScript("""
                (async () => { const t = performance.now(); const b = await (await fetch('/large?\(64 << 20)')).arrayBuffer();
                  return Math.round(performance.now() - t) + ' ms ' + b.byteLength; })()
                """, timeout: .seconds(120)).stringValue) ?? "failed"
            let small = (try? await page.evaluateJavaScript("""
                (async () => { const t = performance.now(); let n = 0;
                  for (let i = 0; i < 200; i++) n += (await (await fetch('/policy/page?' + i)).text()).length;
                  return Math.round(performance.now() - t) + ' ms ' + n; })()
                """, timeout: .seconds(120)).stringValue) ?? "failed"
            memory.stop()
            print(String(
                format: "bench rewrite run %d (%@): 64 MB %@; 200 small %@; peak footprint %.0f MB (+%.0f MB); app CPU %.0f ms",
                run, kind, large, small, memory.peakMB, memory.peakMB - memory.startMB,
                ProcessCPU.used(from: cpu, to: ProcessCPU.sample()).app * 1000))
            page.close(force: true)
            _ = await SelfTest.waitUntil { page.state == .closed }
            view.removeFromSuperview()
            try? await Task.sleep(for: .seconds(1))
        }
    }

    package static func requests() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cefswift-bench-\(getpid()).bin")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        if let handle = try? FileHandle(forWritingTo: file) {
            for _ in 0..<(BenchmarkPages.bigSize >> 20) { handle.write(Data(count: 1 << 20)) }
            try? handle.close()
        }
        BenchmarkPages.bigFile = file
        defer { try? FileManager.default.removeItem(at: file) }
        let kinds = ["data", "stream", "file"]
        for run in 1...(3 * kinds.count) {
            let kind = kinds[(run - 1) % kinds.count]
            var configuration = CefPage.Configuration()
            configuration.requestFilter = CefRequestFilter { request in
                if request.url?.path == "/blocked" { return .block }
                return .setHeaders(["X-Bench": "1"])
            }
            let page = CefPage(url: URL(string: "selftest://bench/page.html?big=/big-\(kind)")!, configuration: configuration)
            let view = CefWindowedPageView(page: page)
            view.frame = SelfTest.window.contentView!.bounds
            let meter = MainThreadMeter()
            let memory = MemorySampler()
            CefDiagnostics.isEnabled = true
            CefDiagnostics.reset()
            let cpu = ProcessCPU.sample()
            let start = ContinuousClock.now
            meter.start()
            memory.start()
            SelfTest.window.contentView!.addSubview(view)
            _ = await SelfTest.waitUntil(timeout: .seconds(120)) { page.title.hasPrefix("done") }
            let elapsed = ContinuousClock.now - start
            meter.stop()
            memory.stop()
            let overhead = CefDiagnostics.counter(.requestFilterOverhead)
            print(String(
                format: "bench requests run %d (%@): %@; total %.0f ms; main thread busy %.1f%% (%.0f ms); peak footprint %.0f MB (+%.0f MB); app CPU %.0f ms; request filter overhead %.2f µs each (%d)",
                run, kind, page.title, elapsed.benchMilliseconds, meter.busyFraction * 100, meter.busy.benchMilliseconds,
                memory.peakMB, memory.peakMB - memory.startMB, ProcessCPU.used(from: cpu, to: ProcessCPU.sample()).app * 1000,
                overhead.microsecondsEach, overhead.count))
            page.close(force: true)
            _ = await SelfTest.waitUntil { page.state == .closed }
            view.removeFromSuperview()
            try? await Task.sleep(for: .seconds(1))
        }
    }
}

/// The benchmark's pages: 500 small responses and one of 200 MB.
package struct BenchmarkPages: CefSchemeHandler {
    static let bigSize = 200 << 20
    nonisolated(unsafe) static var bigFile: URL?

    package init() {}

    package func response(for request: CefSchemeRequest) async -> CefSchemeResponse {
        switch request.url?.path {
        case "/page.html":
            return CefSchemeResponse(mimeType: "text/html", body: Data("""
                <title>loading</title>
                <script>
                (async () => {
                  const t0 = performance.now();
                  await Promise.all(Array.from({ length: 500 }, (_, i) => fetch('/small/' + i).then(r => r.arrayBuffer())));
                  const t1 = performance.now();
                  const reader = (await fetch(new URLSearchParams(location.search).get('big') ?? '/big-data')).body.getReader();
                  let n = 0;
                  for (;;) { const { done, value } = await reader.read(); if (done) break; n += value.length; }
                  const t2 = performance.now();
                  document.title = `done small ${Math.round(t1 - t0)} ms, big ${Math.round(t2 - t1)} ms, ${n} bytes`;
                })();
                </script>
                """.utf8))
        case "/animated.html":
            return CefSchemeResponse(mimeType: "text/html", body: Data(Self.animatedPage.utf8))
        case "/timers.html":
            return CefSchemeResponse(mimeType: "text/html", body: Data(Self.timersPage.utf8))
        case "/frames.html":
            return CefSchemeResponse(mimeType: "text/html", body: Data(Self.framesPage.utf8))
        case "/bridge.html":
            return CefSchemeResponse(mimeType: "text/html", body: Data(TransportBench.page.utf8))
        case "/axlarge.html":
            return CefSchemeResponse(mimeType: "text/html", body: Data(TransportBench.largeAccessibilityPage.utf8))
        case "/damage.html":
            return CefSchemeResponse(mimeType: "text/html", body: Data(CompositorStage.damagePage.utf8))
        case "/animation.html":
            return CefSchemeResponse(mimeType: "text/html", body: Data(AnimationStage.page.utf8))
        case "/compositor.html":
            return CefSchemeResponse(mimeType: "text/html", body: Data(CompositorStage.page.utf8))
        case "/big-data":
            return CefSchemeResponse(mimeType: "application/octet-stream", body: Data(count: Self.bigSize))
        case "/big-stream":
            return CefSchemeResponse(
                mimeType: "application/octet-stream",
                body: .stream(GeneratedChunks(count: Self.bigSize >> 20, size: 1 << 20), length: Self.bigSize))
        case "/big-file":
            guard let file = Self.bigFile else { return .notFound() }
            return CefSchemeResponse(mimeType: "application/octet-stream", body: .file(file))
        default:
            return CefSchemeResponse(mimeType: "text/plain", body: Data(repeating: 0x61, count: 1024))
        }
    }
}

/// `count` chunks of `size` zero bytes, made as they are read.
struct GeneratedChunks: AsyncSequence, Sendable {
    package let count: Int
    package let size: Int

    struct AsyncIterator: AsyncIteratorProtocol {
        var remaining: Int
        let size: Int

        package mutating func next() async -> Data? {
            guard remaining > 0 else { return nil }
            remaining -= 1
            return Data(count: size)
        }
    }

    func makeAsyncIterator() -> AsyncIterator { AsyncIterator(remaining: count, size: size) }
}
