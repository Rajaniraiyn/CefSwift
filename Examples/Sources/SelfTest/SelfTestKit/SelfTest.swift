import AppKit
import CefKit

/// End-to-end checks of CefSwift against the real Chromium runtime.
///
/// Launch the bundled app; it runs every check, prints one line per result
/// and exits with the number of failures (124 if the watchdog fires).
/// Harness.swift describes deadlines, skip categories, `SELFTEST_STRICT`,
/// `SELFTEST_ISOLATED` and `SELFTEST_JSON`.
@MainActor
package enum SelfTest {
    package static let bridge = CefBridge(name: "app")
    package static var window: NSWindow!
    package static var failures = 0
    package static let started = ContinuousClock.now
    /// An HTTPS origin served by a scheme handler (`CapabilityPages`), without
    /// a network.
    package static let capabilityOrigin = URL(string: "https://cefswift.test")!

    package static func check(_ name: String, _ passed: Bool, detail: String = "") {
        if !passed { failures += 1 }
        print("\(passed ? "PASS" : "FAIL") \(name)\(passed || detail.isEmpty ? "" : " — \(detail)")")
    }

    package static func expect(_ name: String, _ body: () async throws -> Bool) async {
        await expect(name) { (try await body(), "") }
    }

    /// Checks what `body` returns, with the detail to report if it fails; a
    /// thrown error fails the check.
    package static func expect(_ name: String, _ body: () async throws -> (passed: Bool, detail: String)) async {
        do {
            let (passed, detail) = try await body()
            check(name, passed, detail: detail)
        } catch {
            check(name, false, detail: "\(error)")
        }
    }

    /// Shows `page` in a windowed view that fills the test window, less
    /// `inset` points at the top and bottom.
    package static func hostWindowed(_ page: CefPage, inset: CGFloat = 0) -> CefWindowedPageView {
        let view = CefWindowedPageView(page: page)
        host(view, inset: inset)
        return view
    }

    /// Shows `page` in an offscreen view, as ``hostWindowed(_:inset:)``.
    package static func hostOffscreen(_ page: CefPage, inset: CGFloat = 0) -> CefOffscreenPageView {
        let view = CefOffscreenPageView(page: page)
        host(view, inset: inset)
        return view
    }

    private static func host(_ view: NSView, inset: CGFloat) {
        view.frame = window.contentView!.bounds.insetBy(dx: 0, dy: inset)
        view.autoresizingMask = [.width, .height]
        window.contentView!.addSubview(view)
    }

    /// Closes a hosted page, waits until it has closed and removes its view.
    package static func closeHosted(_ page: CefPage, _ view: NSView) async {
        page.close(force: true)
        _ = await waitUntil { page.state == .closed }
        view.removeFromSuperview()
    }

    /// Whether `target` (the test window by default) is on screen, which
    /// checks that need frames painted ask before they run. A window just
    /// ordered in, or one of an app macOS has not activated yet, reports
    /// itself occluded for a moment, as a hosted runner's often does: when
    /// it is not visible, bring it forward and wait for it once, so only a
    /// screen that stays locked or asleep makes the caller skip.
    package static func isOnScreen(_ target: NSWindow? = nil, timeout: Duration = .seconds(5)) async -> Bool {
        let target = target ?? window!
        if target.occlusionState.contains(.visible) { return true }
        NSApp.activate()
        target.orderFrontRegardless()
        return await waitUntil(timeout: timeout) { target.occlusionState.contains(.visible) }
    }

    package static let notOnScreen = "the test window is not visible (screen locked or asleep?)"

    package static func waitUntil(timeout: Duration = .seconds(15), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    /// Whether `page` finishes loading what it loads within `timeout`
    /// (``CefPage/waitUntilLoaded(timeout:)``), showing `title` when one
    /// is given.
    package static func loaded(_ page: CefPage, title: String? = nil, timeout: Duration = .seconds(15)) async -> Bool {
        guard (try? await page.waitUntilLoaded(timeout: timeout)) != nil else { return false }
        return title.map { page.title == $0 } ?? true
    }

    /// Whether every one of `pages` finishes loading within `timeout`,
    /// as ``loaded(_:title:timeout:)``.
    package static func allLoaded(_ pages: [CefPage], title: String? = nil, timeout: Duration = .seconds(15)) async -> Bool {
        var all = true
        for page in pages where !(await loaded(page, title: title, timeout: timeout)) { all = false }
        return all
    }

    /// Loads `url` in `page` and returns whether that navigation finishes
    /// within `timeout`, showing `title` when one is given.
    package static func load(_ url: URL, in page: CefPage, title: String? = nil, timeout: Duration = .seconds(15)) async -> Bool {
        guard (try? await page.load(url).waitUntilLoaded(timeout: timeout)) != nil else { return false }
        return title.map { page.title == $0 } ?? true
    }

    package static func waitUntilAsync(timeout: Duration = .seconds(10), _ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    /// Runs `body` while a page shows in a visible window, then closes it.
    /// Chromium's profile file saves (`Bookmarks` among them) wait while
    /// the app shows no page, as a group run on its own may not.
    package static func withVisiblePage<T>(_ body: @MainActor () async -> T) async -> T {
        let window = CefWindow(page: CefPage(url: URL(string: "selftest://app/second.html")!))
        window.show()
        _ = await loaded(window.page, title: "second")
        let result = await body()
        window.close()
        _ = await waitUntil { window.isClosed && window.page.state == .closed }
        return result
    }
}
