import AppKit
@_spi(Testing) import CefKit
import CefSwiftUI
import SelfTestKit

/// Checks that `CefPage.lifecycle` and the page's own
/// `document.visibilityState` agree as windows are covered, minimized,
/// ordered out and tabbed, the app is hidden and views are hidden, in each
/// kind of host; and the energy saver's offscreen frame rate.
extension SelfTest {
    package static func lifecycleChecks() async {
        window.orderOut(nil)
        defer { window.orderFront(nil) }
        for host in BenchmarkHost.allCases {
            await lifecycleChecks(in: host)
        }
        await tabGroupChecks(.windowed)
        await tabGroupChecks(.chromeStyle)
        await energyPolicyChecks()
        await chromiumMessageLoopChecks()
        await runProbe("messageLoop", label: "CEF's external message pump")
        await runProbe("stopRun", label: "stop: of the app's run loop")
    }

    /// Whether the app's outermost `NSApp.run()` returned (stopRun probe).
    package static var stopRunReturned = false

    /// In a probe with the default ``CefRuntime/MessageLoop/chromium``:
    /// `stop:` of the app's outermost loop returns from `NSApp.run()` in
    /// `main`, which runs it again; Chromium's loop starts again under it
    /// and pages still work.
    package static func stopRunProbeChecks() async {
        guard let hosted = await HostedBenchmarkPage(.windowed, url: URL(string: "selftest://bench/page.html")!) else {
            check("a windowed page opens", false)
            return
        }
        _ = try? await hosted.page.waitUntilLoaded(timeout: .seconds(20))
        NSApp.stop(nil)
        if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                         timestamp: 0, windowNumber: 0, context: nil, subtype: 0,
                                         data1: 0, data2: 0) {
            NSApp.postEvent(wake, atStart: false)
        }
        // Resumes only in the second run.
        check("stop: returns from the app's NSApp.run()", await waitUntil(timeout: .seconds(10)) { stopRunReturned })
        check("Chromium's loop is below the app's again", CefRuntime.shared.runsChromiumLoopBelowApplication)
        let sum = try? await hosted.page.evaluateJavaScript("2 + 3")
        check("the page answers after run() starts again", sum?.doubleValue == 5, detail: "\(String(describing: sum))")
        await hosted.close()
    }

    /// With the default ``CefRuntime/MessageLoop/chromium``, in this app
    /// (initialized before `NSApp.run()`): Chromium's loop is below the
    /// app's, as in Chrome, pages work, a nested `-[NSApplication run]`
    /// keeps Chromium running and ends with `stop:`, and Chromium's own
    /// timers run on time.
    static func chromiumMessageLoopChecks() async {
        check("message loop: Chromium's own loop runs below -[NSApplication run]",
              CefRuntime.shared.runsChromiumLoopBelowApplication)
        await messageLoopPageChecks()

        guard let hosted = await HostedBenchmarkPage(.windowed, url: URL(string: "selftest://bench/page.html")!) else {
            check("message loop: a windowed page opens", false)
            return
        }
        _ = try? await hosted.page.waitUntilLoaded(timeout: .seconds(20))
        // A nested run of the app's loop, as a modal-style helper would
        // make, which `stop:` ends while Chromium keeps working inside it.
        let nested = NestedRun()
        Task { @MainActor in
            // Only inside the nested run: stop: of the outer one would end the app.
            _ = await waitUntil(timeout: .seconds(10)) { nested.started }
            nested.answered = (try? await hosted.page.evaluateJavaScript("6 * 7"))?.doubleValue
            guard nested.started, !nested.ended else { return }
            NSApp.stop(nil)
            // stop: takes effect after the next event.
            if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                             timestamp: 0, windowNumber: 0, context: nil, subtype: 0,
                                             data1: 0, data2: 0) {
                NSApp.postEvent(wake, atStart: false)
            }
        }
        // From a run loop timer, not the main queue: inside a main-queue
        // block the main actor's other work could not run.
        let start = Timer(fire: Date(), interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated {
                nested.started = true
                NSApp.run()
                nested.ended = true
            }
        }
        RunLoop.main.add(start, forMode: .default)
        check("message loop: stop: ends a nested -[NSApplication run]",
              await waitUntil(timeout: .seconds(10)) { nested.ended })
        check("message loop: a page answers inside the nested run", nested.answered == 42,
              detail: "\(String(describing: nested.answered))")
        check("message loop: Chromium's loop is still below the app's after it",
              CefRuntime.shared.runsChromiumLoopBelowApplication)
        let after = try? await hosted.page.evaluateJavaScript("1 + 1")
        check("message loop: the page still answers after it", after?.doubleValue == 2)

        // A timer Chromium's main thread sets for itself, after the main
        // thread has been quiet: Chromium wakes for it, nothing polls.
        var late: [Duration] = []
        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(400))
            let posted = ContinuousClock.now
            let ran: Duration = await withCheckedContinuation { continuation in
                CefRuntime.shared.postChromiumTimer(after: .milliseconds(50)) {
                    continuation.resume(returning: ContinuousClock.now - posted)
                }
            }
            late.append(ran - .milliseconds(50))
        }
        late.sort()
        check("message loop: Chromium's own 50 ms timers run within 20 ms of their time", late[2] < .milliseconds(20),
              detail: "late \(late)")
        await hosted.close()
    }

    /// What happened in the nested run of ``chromiumMessageLoopChecks()``.
    @MainActor private final class NestedRun {
        var started = false
        var ended = false
        var answered: Double?
    }

    /// In a probe started with ``CefRuntime/MessageLoop/external``: CEF's
    /// external pump runs pages, and the probe's quit checks see Chromium
    /// shut down.
    package static func messageLoopProbeChecks() async {
        check("CEF's external pump runs Chromium's work", !CefRuntime.shared.isRunningChromiumMessageLoop)
        await messageLoopPageChecks()
    }

    /// Pages load and talk to the main thread at once.
    static func messageLoopPageChecks() async {
        guard let hosted = await HostedBenchmarkPage(.windowed, url: URL(string: "selftest://bench/animated.html")!) else {
            check("a windowed page opens", false)
            return
        }
        let page = hosted.page
        check("the page loads", await waitUntil { page.title == "animated" })
        // Twenty title changes 10 ms apart, each a message to the main thread.
        let started = ContinuousClock.now
        _ = try? await page.evaluateJavaScript("""
            let n = 0; (function next() { document.title = 't' + (++n); if (n < 20) setTimeout(next, 10); })(); n
            """)
        let arrived = await waitUntil(timeout: .seconds(5)) { page.title == "t20" }
        let elapsed = ContinuousClock.now - started
        check("a page's title changes reach the main thread at once", arrived && elapsed < .seconds(2),
              detail: "\(page.title) after \(elapsed)")
        let sum = try? await page.evaluateJavaScript("1 + 1")
        check("evaluateJavaScript answers", sum?.doubleValue == 2, detail: "\(String(describing: sum))")
        await hosted.close()
    }

    /// Whether the page and its document agree that it is visible (or
    /// hidden), within a few seconds: Chromium notices covered windows
    /// with a delay.
    static func agree(_ page: CefPage, visible: Bool) async -> (Bool, String) {
        var visibility = "?"
        let agreed = await waitUntilAsync(timeout: .seconds(6)) {
            visibility = (try? await page.evaluateJavaScript("document.visibilityState").stringValue) ?? "?"
            return page.lifecycle.isVisible == visible && visibility == (visible ? "visible" : "hidden")
        }
        return (agreed, "lifecycle \(page.lifecycle), page \(visibility)")
    }

    package static func lifecycleChecks(in host: BenchmarkHost) async {
        guard let hosted = await HostedBenchmarkPage(host, url: URL(string: "selftest://bench/animated.html")!) else {
            check("lifecycle \(host): opens", false)
            return
        }
        let page = hosted.page
        _ = await waitUntil { page.title == "animated" }
        let name = "lifecycle \(host.rawValue)"
        func expectAgreement(_ step: String, visible: Bool) async {
            var (agreed, detail) = await agree(page, visible: visible)
            // Another app's window over the test window (a screen-sharing
            // overlay, say) hides it for real; then both must say hidden.
            if !agreed, visible, !hosted.window.occlusionState.contains(.visible) {
                print("NOTE \(name): \(step): another window covers the test window")
                (agreed, detail) = await agree(page, visible: false)
            }
            check("\(name): \(step) — \(visible ? "visible" : "hidden") to both", agreed, detail: detail)
        }
        await expectAgreement("shown", visible: true)

        let cover = NSWindow(
            contentRect: hosted.window.frame.insetBy(dx: -40, dy: -40), styleMask: [.borderless],
            backing: .buffered, defer: false)
        cover.isReleasedWhenClosed = false
        cover.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        cover.orderFrontRegardless()
        await expectAgreement("covered by a window", visible: false)
        cover.close()
        await expectAgreement("uncovered", visible: true)

        hosted.window.miniaturize(nil)
        await expectAgreement("minimized", visible: false)
        hosted.window.deminiaturize(nil)
        await expectAgreement("restored", visible: true)

        NSApp.hide(nil)
        await expectAgreement("app hidden", visible: false)
        NSApp.unhide(nil)
        hosted.window.orderFrontRegardless()
        await expectAgreement("app shown", visible: true)

        if host != .chromeStyle {
            hosted.window.orderOut(nil)
            await expectAgreement("window ordered out", visible: false)
            hosted.window.orderFrontRegardless()
            await expectAgreement("window ordered in", visible: true)
            let view = hosted.window.contentView?.subviews.first
            view?.isHidden = true
            await expectAgreement("view hidden", visible: false)
            view?.isHidden = false
            await expectAgreement("view shown", visible: true)
        }

        if host != .offscreen {
            // Focus: active exactly when the page has focus.
            hosted.window.makeKeyAndOrderFront(nil)
            if host == .windowed, let native = page.nativeView { hosted.window.makeFirstResponder(native) }
            var detail = ""
            let consistent = await waitUntilAsync(timeout: .seconds(3)) {
                let focus = (try? await page.evaluateJavaScript("document.hasFocus()").boolValue) ?? nil
                detail = "lifecycle \(page.lifecycle), hasFocus \(focus.map(String.init) ?? "?"), app active \(NSApp.isActive)"
                return focus == (page.lifecycle == .active)
            }
            check("\(name): active exactly when the page has focus", consistent, detail: detail)
        }
        let closedPromptly = await hosted.close(within: .seconds(2))
        check("\(name): a browser closes within 2 s of close(force:)", closedPromptly, detail: "\(page.state)")
        check("\(name): a closed browser is hidden", page.lifecycle == .hidden, detail: "\(page.lifecycle)")
    }

    /// Two pages as tabs of one native tab group: only the selected
    /// tab is visible.
    static func tabGroupChecks(_ host: BenchmarkHost) async {
        guard let first = await HostedBenchmarkPage(host, url: URL(string: "selftest://bench/animated.html")!),
              let second = await HostedBenchmarkPage(host, url: URL(string: "selftest://bench/animated.html")!)
        else {
            check("lifecycle \(host.rawValue) tabs: open", false)
            return
        }
        _ = await waitUntil { first.page.title == "animated" && second.page.title == "animated" }
        first.window.addTabbedWindow(second.window, ordered: .above)
        second.window.makeKeyAndOrderFront(nil)
        // The selected tab is visible unless another app's window covers it.
        func selected(_ hosted: HostedBenchmarkPage) async -> (Bool, String) {
            let result = await agree(hosted.page, visible: true)
            guard !result.0, !hosted.window.occlusionState.contains(.visible) else { return result }
            print("NOTE lifecycle \(host.rawValue) tabs: another window covers the test window")
            return await agree(hosted.page, visible: false)
        }
        let (firstHidden, detail1) = await agree(first.page, visible: false)
        let (secondVisible, detail2) = await selected(second)
        check("lifecycle \(host.rawValue) tabs: the tab not selected is hidden to both, the selected one visible",
              firstHidden && secondVisible, detail: "\(detail1); \(detail2)")
        first.window.tabGroup?.selectedWindow = first.window
        let (firstVisible, detail3) = await selected(first)
        let (secondHidden, detail4) = await agree(second.page, visible: false)
        check("lifecycle \(host.rawValue) tabs: switching tabs swaps them", firstVisible && secondHidden,
              detail: "\(detail3); \(detail4)")
        await second.close()
        await first.close()
    }

    /// Animation frames a second in an offscreen page, counted over half
    /// a second.
    static func animationFrameRate(_ page: CefPage) async -> Int {
        (try? await page.evaluateJavaScript("""
            new Promise(resolve => {
              let frames = 0; const start = performance.now();
              const tick = () => {
                frames++;
                const elapsed = performance.now() - start;
                elapsed < 500 ? requestAnimationFrame(tick) : resolve(Math.round(frames * 1000 / elapsed));
              };
              requestAnimationFrame(tick);
            })
            """).intValue) ?? 0
    }

    static func energyPolicyChecks() async {
        guard let hosted = await HostedBenchmarkPage(.offscreen, url: URL(string: "selftest://bench/animated.html")!) else { return }
        _ = await waitUntil { hosted.page.title == "animated" }
        try? await Task.sleep(for: .milliseconds(500))
        let page = hosted.page
        /// The rate Chromium was told and, where the check reads them, the
        /// page's animation frames in each of three seconds.
        func sample(frames: Bool) async -> String {
            try? await Task.sleep(for: .milliseconds(300))
            var rates: [Int] = []
            if frames { for _ in 0..<3 { rates.append(await animationFrameRate(page)) } }
            return "\(page.currentOffscreenFrameRate ?? -1) \(rates)"
        }
        let normal = await sample(frames: false)
        CefRuntime.shared.simulateEnergyConditions(lowPowerMode: true, thermalState: .nominal)
        let lowPower = await sample(frames: true)
        hosted.window.contentView?.subviews.first?.isHidden = true
        try? await Task.sleep(for: .milliseconds(300))
        hosted.window.contentView?.subviews.first?.isHidden = false
        let shownAgain = await sample(frames: true)
        CefRuntime.shared.simulateEnergyConditions(lowPowerMode: false, thermalState: .serious)
        let hot = await sample(frames: true)
        CefRuntime.shared.energyPolicy = .disabled
        let off = await sample(frames: false)
        CefRuntime.shared.energyPolicy = .automatic
        CefRuntime.shared.stopSimulatingEnergyConditions()
        let back = await sample(frames: false)
        // On battery with Low Power Mode on, the Mac itself constrains energy.
        let unsimulated = ProcessInfo.processInfo.isLowPowerModeEnabled
            || [.serious, .critical].contains(ProcessInfo.processInfo.thermalState) ? 30 : 60
        func rate(_ sample: String) -> Int { Int(sample.split(separator: " ")[0]) ?? -1 }
        func median(_ values: [Int]) -> Int { values.isEmpty ? .max : values.sorted()[values.count / 2] }
        func frames(_ sample: String) -> [Int] {
            sample.drop { $0 != "[" }.dropFirst().dropLast().split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        }
        check("energy saver: offscreen frame rate drops to 30 in Low Power Mode and under thermal pressure, and comes back",
              rate(normal) == unsimulated && rate(lowPower) == 30 && rate(hot) == 30 && rate(off) == 60
                  && rate(back) == unsimulated
                  && median(frames(lowPower)) <= 35 && median(frames(hot)) <= 35
                  && median(frames(shownAgain)) <= 35,
              detail: "rate and frames: normal \(normal), low power \(lowPower), hidden and shown \(shownAgain), serious thermal \(hot), saver off \(off), after \(back)")
        print("NOTE energy saver: normal \(normal), low power \(lowPower), hidden and shown \(shownAgain), serious thermal \(hot), saver off \(off), after \(back)")
        await hosted.close()
    }
}
