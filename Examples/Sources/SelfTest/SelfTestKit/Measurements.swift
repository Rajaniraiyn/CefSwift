import AppKit
@_spi(Testing) import CefKit
import Darwin

// What the benchmarks measure with, and the checks too: main-thread time,
// memory, CPU, hosts and frames.

/// Time the main run loop spends awake, from a run-loop observer.
@MainActor
package final class MainThreadMeter {
    private var observer: CFRunLoopObserver?
    private var wokeAt: UInt64 = 0
    package private(set) var busy: Duration = .zero
    private var startedAt: ContinuousClock.Instant = .now
    private var stoppedAt: ContinuousClock.Instant = .now

    package init() {}

    package func start() {
        busy = .zero
        startedAt = .now
        wokeAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue, true, 0
        ) { [weak self] _, activity in
            MainActor.assumeIsolated { self?.observe(activity) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    private func observe(_ activity: CFRunLoopActivity) {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        if activity == .afterWaiting {
            wokeAt = now
        } else if activity == .beforeWaiting, wokeAt != 0 {
            busy += .nanoseconds(Int64(now - wokeAt))
            wokeAt = 0
        }
    }

    package func stop() {
        stoppedAt = .now
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
    }

    package var busyFraction: Double { busy.seconds / max((stoppedAt - startedAt).seconds, 0.001) }
}

/// The app process's physical footprint, sampled every 20 ms.
@MainActor
package final class MemorySampler {
    private var timer: Timer?
    package private(set) var peakMB = 0.0
    package private(set) var startMB = 0.0

    package init() {}

    nonisolated static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    package func start() {
        startMB = Self.footprintMB()
        peakMB = startMB
        // Sampled off the main thread, so a busy main thread cannot hide a peak.
        let sampler = Thread {
            while !Thread.current.isCancelled {
                let value = MemorySampler.footprintMB()
                DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in
                    if let self, value > self.peakMB { self.peakMB = value }
                } }
                usleep(20_000)
            }
        }
        sampler.start()
        samplerThread = sampler
    }

    private var samplerThread: Thread?

    package func stop() {
        samplerThread?.cancel()
        samplerThread = nil
        let value = Self.footprintMB()
        if value > peakMB { peakMB = value }
    }
}

extension Duration {
    package var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
    package var benchMilliseconds: Double { seconds * 1000 }
}

/// Hosts the lifecycle and frame benchmarks compare.
package enum BenchmarkHost: String, CaseIterable {
    case windowed, chromeStyle, offscreen
}

/// A page shown in one kind of host, in a window of its own.
@MainActor
package final class HostedBenchmarkPage {
    package let page: CefPage
    package let window: NSWindow
    private var pageWindow: CefWindow?

    package init?(_ host: BenchmarkHost, url: URL, frame: CGRect = CGRect(x: 200, y: 200, width: 640, height: 480)) async {
        var configuration = CefPage.Configuration()
        switch host {
        case .windowed, .chromeStyle:
            page = CefPage(url: url, configuration: configuration)
        case .offscreen:
            configuration.rendering = .offscreen
            page = CefPage(url: url, configuration: configuration)
        }
        switch host {
        case .chromeStyle:
            var configuration = CefWindow.Configuration()
            configuration.frame = frame
            let pageWindow = CefWindow(page: page, configuration: configuration)
            self.pageWindow = pageWindow; pageWindow.show()
            guard await SelfTest.waitUntil({ pageWindow.window != nil }), let window = pageWindow.window else { return nil }
            self.window = window; window.level = .floating
        case .windowed, .offscreen:
            window = NSWindow(
                contentRect: frame, styleMask: [.titled, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.level = .floating
            let view: NSView
            if host == .windowed {
                let windowed = CefWindowedPageView(page: page)
                view = windowed
            } else {
                let offscreen = CefOffscreenPageView(page: page)
                view = offscreen
            }
            view.frame = window.contentView!.bounds
            view.autoresizingMask = [.width, .height]
            window.contentView!.addSubview(view)
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Closes the page, then its window, and returns whether the page
    /// closed within `timeout`, before its window did.
    @discardableResult
    package func close(within timeout: Duration = .seconds(15)) async -> Bool {
        page.close(force: true)
        let closed = await SelfTest.waitUntil(timeout: timeout) { page.state == .closed }
        if pageWindow == nil { window.close() }
        // Its own window: another test window may stay open.
        _ = await SelfTest.waitUntil { page.state == .closed && (pageWindow?.isClosed ?? true) }
        return closed
    }
}

/// CPU time of this process and its helpers.
package enum ProcessCPU {
    private static let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom)
    }()

    /// Seconds of CPU time used so far, by process identifier.
    package static func sample() -> [pid_t: Double] {
        var pids = [getpid()]
        var children = [pid_t](repeating: 0, count: 64)
        let count = proc_listchildpids(getpid(), &children, Int32(children.count * MemoryLayout<pid_t>.size))
        if count > 0 { pids += children.prefix(Int(count)) }
        var result: [pid_t: Double] = [:]
        for pid in pids where pid > 0 {
            var info = rusage_info_v2()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            if status == 0 { result[pid] = Double(info.ri_user_time + info.ri_system_time) * timebase / 1e9 }
        }
        return result
    }

    /// CPU seconds used between two samples, and the app's own share.
    package static func used(from start: [pid_t: Double], to end: [pid_t: Double]) -> (total: Double, app: Double) {
        let total = end.reduce(0.0) { $0 + max($1.value - (start[$1.key] ?? 0), 0) }
        return (total, (end[getpid()] ?? 0) - (start[getpid()] ?? 0))
    }
}

/// An offscreen host that shows frames and records when each arrives.
@MainActor
package final class FrameProbeView: NSView, CefOffscreenHost {
    package var paints: [CFTimeInterval] = []
    private var displayLink: CADisplayLink?
    private weak var driven: CefPage?
    private var retries = false

    /// Requests a frame from `page` on every display refresh (and again
    /// 4 ms later with `retry`); `nil` stops.
    package func drive(_ page: CefPage?, retry: Bool) {
        displayLink?.invalidate()
        displayLink = nil
        driven = page
        retries = retry
        guard page != nil else { return }
        let link = displayLink(target: self, selector: #selector(refresh))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func refresh() {
        driven?.sendExternalBeginFrame()
        if retries {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.004) { [weak self] in
                MainActor.assumeIsolated { self?.driven?.sendExternalBeginFrame() }
            }
        }
    }

    package override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { nil }

    package var offscreenViewInfo: CefOffscreenViewInfo {
        CefOffscreenViewInfo(size: bounds.size, deviceScaleFactor: window?.backingScaleFactor ?? 2)
    }

    package func offscreenDidPaint(_ frame: CefOffscreenFrame, element: CefOffscreenPaintElement) {
        guard element == .view, case let .accelerated(surface, _) = frame else { return }
        paints.append(CACurrentMediaTime())
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = surface
        CATransaction.commit()
    }

    package func offscreenDidChangeCursor(_ cursor: CefCursorType) {}
    package func offscreenPopupDidChangeVisibility(_ visible: Bool) {}
    package func offscreenPopupDidResize(_ rect: CGRect) {}
    package func offscreenDidChangeCompositionRange(_ range: NSRange, characterBounds: [CGRect]) {}
    package func offscreenDidChangeSelection(_ selectedText: String, selectedRange: NSRange) {}
}
