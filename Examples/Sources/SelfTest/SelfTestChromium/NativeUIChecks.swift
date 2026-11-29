import AppKit
@_spi(Testing) import CefChromium
@_spi(Testing) import CefKit
import CefSwiftUI
import SwiftUI
import SelfTestKit

/// Checks of what CefSwift does through Chromium's AppKit classes: presenting
/// Chromium's surfaces as the app asks, and swipe navigation with
/// its indicator. A CEF update that renames those classes fails here.
extension SelfTest {
    package static func nativeUIChecks() async {
        if let folder = ProcessInfo.processInfo.environment[surfaceDumpEnvironmentKey] {
            await runSurfaceInventory(to: folder)
            return
        }
        CefChromiumTesting.activate()
        let features = CefTesting.runtimeHookFeatures
        check("runtime hooks: every feature's AppKit classes and methods exist",
              !features.isEmpty && features.allSatisfy(\.missing.isEmpty),
              detail: features.filter { !$0.missing.isEmpty }.map { "\($0.name): \($0.missing.joined(separator: ", "))" }
                  .joined(separator: "; "))
        for feature in features {
            print("     \(feature.name): \(feature.missing.isEmpty ? "installed" : "unavailable")")
        }
        await bubbleChecks()
        await statusBubbleOffAtCreationChecks()
        await chromeSwipeChecks()
    }

    // MARK: Chromium's surfaces

    /// A status bubble hidden in the window's configuration is switched off
    /// in Chromium: no window for it ever attaches, and the hovered link's
    /// address still reaches `statusText`.
    static func statusBubbleOffAtCreationChecks() async {
        guard let server = try? await LocalServer.start() else {
            skip("surfaces: status bubble off at creation", because: "could not start a local HTTP server", .environment)
            return
        }
        defer { server.stop() }
        let page = CefPage(url: URL(string: "http://127.0.0.1:\(server.port)/page")!)
        var configuration = CefWindow.Configuration()
        configuration.frame = CGRect(x: 160, y: 160, width: 900, height: 640)
        var policy = CefChromiumSurface.Policy()
        policy[.statusBubble] = .hidden
        policy[.zoom] = .hidden
        configuration.chromiumSurfacePolicy = policy
        let window = CefWindow(page: page, configuration: configuration)
        window.show()
        defer { window.close() }
        guard await loaded(page, title: "page"), let nsWindow = window.window else {
            check("surfaces: status bubble off at creation: page loads", false, detail: page.title)
            return
        }
        check("surfaces: chromiumSurfacePolicy starts as the configuration's", window.chromiumSurfacePolicy[.statusBubble] == .hidden)
        nsWindow.orderFrontRegardless()
        var hovered = false
        for _ in 0..<5 where !hovered {
            _ = try? await page.devTools.send("Input.dispatchMouseEvent", ["type": "mouseMoved", "x": 1, "y": 1])
            let point = try? await page.evaluateJavaScript(
                "(() => { const r = document.getElementById('link').getBoundingClientRect(); return [r.x + 4, r.y + 4]; })()")
            _ = try? await page.devTools.send("Input.dispatchMouseEvent", [
                "type": "mouseMoved", "x": .number(point?[0].doubleValue ?? 0), "y": .number(point?[1].doubleValue ?? 0),
            ])
            hovered = await waitUntil(timeout: .seconds(2)) { !page.statusText.isEmpty }
        }
        // Chromium shows its bubble a moment after the address arrives.
        try? await Task.sleep(for: .milliseconds(800))
        let attached = (nsWindow.childWindows ?? []).filter { NSStringFromClass(type(of: $0)) == "NativeWidgetMacNSWindow" }.count
        if !hovered, !nsWindow.occlusionState.contains(.visible) {
            skip("surfaces: a status bubble hidden at creation is never created",
                 because: "the test window is covered, so Chromium does not hover the page", .environment)
        } else {
            check("surfaces: a status bubble hidden at creation is never created, and statusText still follows the pointer",
                  hovered && attached == 0, detail: "statusText '\(page.statusText)', \(attached) Chromium windows")
        }
        page.execute(.zoomIn)
        try? await Task.sleep(for: .milliseconds(500))
        let zoomWindows = (nsWindow.childWindows ?? []).filter { NSStringFromClass(type(of: $0)) == "NativeWidgetMacNSWindow" }
        check("surfaces: a zoom bubble hidden at creation does not appear", zoomWindows.isEmpty,
              detail: "\(zoomWindows.count) Chromium windows")
    }

    static func bubbleChecks() async {
        guard let server = try? await LocalServer.start() else {
            skip("surfaces", because: "could not start a local HTTP server", .environment)
            return
        }
        defer { server.stop() }
        let pageURL = URL(string: "http://127.0.0.1:\(server.port)/page")!
        let page = CefPage(url: pageURL)
        var configuration = CefWindow.Configuration()
        configuration.frame = CGRect(x: 160, y: 160, width: 900, height: 640)
        let window = CefWindow(page: page, configuration: configuration)
        var announced: [CefChromiumSurface.Kind] = []
        window.onChromiumSurface = { announced.append($0.kind) }
        // In window coordinates: a control wider than the bubble, near the
        // top, with room on both sides.
        let anchorRect = CGRect(x: 240, y: 560, width: 400, height: 24)
        window.chromiumSurfacePolicy.anchor = .rect(anchorRect, alignment: .leading)
        window.show()
        _ = await loaded(page, title: "page")
        guard let nsWindow = window.window else { return }

        // A SwiftUI view in the toolbar registers itself as an anchor (and
        // SwiftUI keeps updating: no update loop).
        window.setToolbar { Text("QR").chromiumSurfaceAnchor([.qrCode]) }
        check("surfaces: a SwiftUI toolbar view becomes an anchor",
              await waitUntil(timeout: .seconds(5)) { window.chromiumSurfacePolicy.anchors[.qrCode] != nil })
        window.chromiumSurfacePolicy.anchors[.qrCode] = nil

        /// The visible surface windows Chromium has attached.
        func visibleSurfaceWindows() -> [NSWindow] {
            (nsWindow.childWindows ?? []).filter {
                NSStringFromClass(type(of: $0)) == "NativeWidgetMacNSWindow" && $0.isVisible && $0.alphaValue > 0
            }
        }

        // Native, anchored.
        page.execute(.createQRCode)
        check("surfaces: QR code recognized and announced",
              await waitUntil { window.chromiumSurfaces.contains { $0.kind == .qrCode } && announced.contains(.qrCode) },
              detail: "\(window.chromiumSurfaces.map { "\($0.kind) '\($0.title)'" })")
        if let qr = window.chromiumSurfaces.first(where: { $0.kind == .qrCode }) {
            func isUnderAnchor(_ rect: CGRect, trailing: Bool = false) -> Bool {
                guard let frame = qr.window?.frame else { return false }
                let anchor = nsWindow.convertToScreen(rect)
                let x = trailing ? frame.maxX - anchor.maxX : frame.minX - anchor.minX
                return abs(x) <= 1 && abs(frame.maxY - (anchor.minY - 4)) <= 1
            }
            check("surfaces: QR code placed under the anchor",
                  await waitUntil(timeout: .seconds(3)) { isUnderAnchor(anchorRect) },
                  detail: "\(qr.window.map { NSStringFromRect($0.frame) } ?? "-")")
            check("surfaces: QR code shows the page's address", qr.url == pageURL, detail: "\(String(describing: qr.url))")
            var frame = nsWindow.frame
            frame.origin.x += 60
            frame.origin.y -= 40
            nsWindow.setFrame(frame, display: true)
            check("surfaces: follow the window as it moves",
                  await waitUntil(timeout: .seconds(3)) { isUnderAnchor(anchorRect) })
            window.chromiumSurfacePolicy.anchors[.qrCode] = .rect(anchorRect, alignment: .trailing)
            check("surfaces: a kind's own anchor takes precedence",
                  await waitUntil(timeout: .seconds(3)) { isUnderAnchor(anchorRect, trailing: true) })
            window.chromiumSurfacePolicy.anchors[.qrCode] = nil
            qr.dismiss()
            check("surfaces: dismiss closes Chromium's surface",
                  await waitUntil(timeout: .seconds(5)) { qr.window?.isVisible != true && window.chromiumSurfaces.isEmpty })
        }

        // Hidden.
        window.chromiumSurfacePolicy[.qrCode] = .hidden
        page.execute(.createQRCode)
        try? await Task.sleep(for: .milliseconds(800))
        check("surfaces: a hidden kind never shows", visibleSurfaceWindows().isEmpty && window.chromiumSurfaces.isEmpty)

        // Custom, from the command.
        var presented: [CefChromiumSurface] = []
        window.setCustomPresentation(for: .qrCode) { presented.append($0) }
        page.execute(.createQRCode)
        check("surfaces: a custom QR code gets the page's address",
              presented.count == 1 && presented[0].url == pageURL && presented[0].window == nil
                  && visibleSurfaceWindows().isEmpty)
        presented.first?.dismiss()
        check("surfaces: dismissing a custom surface removes it", window.chromiumSurfaces.isEmpty)

        // Custom, decided as Chromium's surface appears.
        // Without a presenter, a custom surface goes to onChromiumSurface.
        window.setCustomPresentation(for: .qrCode, nil)
        window.onChromiumSurface = { surface in
            if surface.presentation == .custom { presented.append(surface) }
        }
        window.presentationForChromiumSurface = { $0.kind == .qrCode ? .custom : nil }
        presented = []
        page.execute(.createQRCode)
        check("surfaces: Chromium's surface replaced as it appears",
              await waitUntil(timeout: .seconds(5)) { presented.count == 1 }
                  && presented.first?.url == pageURL && visibleSurfaceWindows().isEmpty,
              detail: "\(presented.count) \(visibleSurfaceWindows().map(\.title))")
        presented.first?.dismiss()
        window.presentationForChromiumSurface = nil
        window.onChromiumSurface = nil

        // Share: Chromium has none without its toolbar; custom here.
        window.setCustomPresentation(for: .share) { presented.append($0) }
        presented = []
        page.execute(.showSharingHub)
        check("surfaces: share goes to the app", presented.first?.kind == .share && presented.first?.url == pageURL)
        presented.first?.dismiss()

        // Find: Chromium's bar, then the app's.
        page.execute(.find)
        check("surfaces: find bar recognized",
              await waitUntil(timeout: .seconds(5)) { window.chromiumSurfaces.contains { $0.kind == .findBar } },
              detail: "\(window.chromiumSurfaces.map { "\($0.kind) '\($0.title)'" })")
        if let findBar = window.chromiumSurfaces.first(where: { $0.kind == .findBar }) {
            let findAnchor = CGRect(x: 40, y: 500, width: 10, height: 10)
            window.chromiumSurfacePolicy.anchors[.findBar] = .rect(findAnchor, alignment: .leading)
            let anchor = nsWindow.convertToScreen(findAnchor)
            check("surfaces: find bar follows its own anchor", await waitUntil(timeout: .seconds(3)) {
                guard let frame = findBar.window?.frame else { return false }
                return abs(frame.minX - anchor.minX) <= 1 && abs(frame.maxY - (anchor.minY - 4)) <= 1
            })
            findBar.dismiss()
            check("surfaces: find bar dismisses", await waitUntil(timeout: .seconds(5)) { findBar.window?.isVisible != true })
        }
        window.setCustomPresentation(for: .findBar) { presented.append($0) }
        presented = []
        page.execute(.find)
        let session = page.findSession
        check("surfaces: a custom find bar starts a find session",
              presented.first?.kind == .findBar && session.isActive && visibleSurfaceWindows().isEmpty)
        // The page has "page" three times in its text.
        func findState(_ active: Int, of count: Int) async -> Bool {
            await waitUntil(timeout: .seconds(5)) {
                session.matchCount == count && session.activeMatch == active && session.isComplete
            }
        }
        session.text = "page"
        check("find session: a new search highlights 1 of 3", await findState(1, of: 3),
              detail: "\(session.activeMatch) of \(session.matchCount)")
        session.next()
        check("find session: next goes to 2 of 3", await findState(2, of: 3),
              detail: "\(session.activeMatch) of \(session.matchCount)")
        session.next()
        session.next()
        check("find session: next wraps around to 1 of 3", await findState(1, of: 3),
              detail: "\(session.activeMatch) of \(session.matchCount)")
        session.previous()
        check("find session: previous wraps back to 3 of 3", await findState(3, of: 3),
              detail: "\(session.activeMatch) of \(session.matchCount)")
        // Only the case changes: the search starts again with its count.
        session.text = "Page"
        check("find session: a search ignoring case matches 1 of 3", await findState(1, of: 3),
              detail: "\(session.activeMatch) of \(session.matchCount)")
        session.isCaseSensitive = true
        check("find session: turning case sensitivity on with the same text searches again, 0 of 0",
              await findState(0, of: 0), detail: "\(session.activeMatch) of \(session.matchCount)")
        session.isCaseSensitive = false
        check("find session: turning it off again finds 1 of 3", await findState(1, of: 3),
              detail: "\(session.activeMatch) of \(session.matchCount)")
        session.text = "zzqqxx"
        check("find session: no matches is 0 of 0", await findState(0, of: 0),
              detail: "\(session.activeMatch) of \(session.matchCount)")
        presented.first?.dismiss()
        check("find session: ends with the surface", !session.isActive && window.chromiumSurfaces.isEmpty)

        // Cast. The embedded configuration turns the media router off, and
        // with it Chromium's Cast dialog; discovering devices would also ask
        // for local network access.
        check("media router: off with the MediaRouter feature off", !CefProfile.default.mediaRouter.isAvailable)
        CefProfile.default.mediaRouter.startDiscovery()
        check("media router: discovery does not start when off", !CefProfile.default.mediaRouter.isDiscovering)
        window.setCustomPresentation(for: .cast) { presented.append($0) }
        presented = []
        page.execute(.castMedia)
        check("surfaces: a custom Cast picker gets the page", presented.first?.kind == .cast && presented.first?.url == pageURL)
        presented.first?.dismiss()

        // Status bubble, from a pointer over a link.
        func hoverLink() async {
            _ = try? await page.devTools.send("Input.dispatchMouseEvent", ["type": "mouseMoved", "x": 1, "y": 1])
            let point = try? await page.evaluateJavaScript(
                "(() => { const r = document.getElementById('link').getBoundingClientRect(); return [r.x + 4, r.y + 4]; })()")
            _ = try? await page.devTools.send("Input.dispatchMouseEvent", [
                "type": "mouseMoved", "x": .number(point?[0].doubleValue ?? 0), "y": .number(point?[1].doubleValue ?? 0),
            ])
        }
        // A hover lasts until the next pointer event: a real pointer that
        // moves over the window, or a window ordered over it, ends it
        // before Chromium shows its bubble. Hover again until it holds.
        nsWindow.orderFrontRegardless()
        var bubbleShown = false
        for _ in 0..<5 where !bubbleShown {
            await hoverLink()
            bubbleShown = await waitUntil(timeout: .seconds(2)) { window.chromiumSurfaces.contains { $0.kind == .statusBubble } }
        }
        if !bubbleShown, page.statusText.isEmpty, !nsWindow.occlusionState.contains(.visible) {
            skip("surfaces: status bubble recognized",
                 because: "the test window is covered, so Chromium does not hover the page", .environment)
        } else {
            check("surfaces: status bubble recognized", bubbleShown,
                  detail: "\(page.statusText) \(window.chromiumSurfaces.map { "\($0.kind)" }), "
                      + "occlusion \(nsWindow.occlusionState.rawValue)")
        }
        // CefChromium's SwiftUI status bubble hides Chromium's and takes the
        // page overlay.
        window.setStatusBubble { Text($0) }
        check("surfaces: an app's status bubble is the page overlay",
              window.pageOverlay != nil && window.chromiumSurfacePolicy[.statusBubble] == .hidden)
        _ = try? await page.devTools.send("Input.dispatchMouseEvent", ["type": "mouseMoved", "x": 1, "y": 1])
        try? await Task.sleep(for: .milliseconds(600))
        // Chromium fades its bubble in by raising its window's alpha, so
        // sample across the fade rather than once.
        var shown = false
        for _ in 0..<5 where !shown {
            await hoverLink()
            shown = await waitUntil(timeout: .seconds(2)) { !page.statusText.isEmpty }
        }
        var leaks: [String] = []
        for _ in 0..<25 {
            leaks += visibleSurfaceWindows().map { "alpha \($0.alphaValue) \(NSStringFromRect($0.frame))" }
            try? await Task.sleep(for: .milliseconds(40))
        }
        check("surfaces: an app's status bubble keeps Chromium's hidden throughout its fade",
              shown && leaks.isEmpty, detail: "\(page.statusText) \(leaks.prefix(3))")
        window.pageOverlay = nil
        window.chromiumSurfacePolicy.presentations[.statusBubble] = nil

        // CefSwiftUI's find bar: a title-bar accessory while the session runs.
        window.setFindBar { _ in Text("Find").padding() }
        func findBarShows() -> Bool {
            nsWindow.titlebarAccessoryViewControllers.contains { !$0.isHidden && $0.view.frame.height > 0 }
        }
        page.execute(.find)
        check("surfaces: SwiftUI find bar shows under the toolbar", await waitUntil(timeout: .seconds(3)) { findBarShows() })
        page.findSession.end()
        check("surfaces: SwiftUI find bar hides when the session ends",
              await waitUntil(timeout: .seconds(3)) { !findBarShows() && window.chromiumSurfaces.isEmpty })

        window.close()
        _ = await waitUntil { window.isClosed }
    }

    // MARK: Swipes

    /// Chrome-style windows swipe with Chrome's `HistorySwiper`; these
    /// checks drive its `HistoryOverlayController` as the swiper does.
    static func chromeSwipeChecks() async {
        var configuration = CefPage.Configuration()
        configuration.allowsBackForwardNavigationGestures = true
        configuration.showsChromiumNavigationGestureIndicator = false
        let page = CefPage(url: URL(string: "selftest://app/second.html")!, configuration: configuration)
        let window = CefWindow(page: page)
        let pageOverlay = NSView()
        window.pageOverlay = pageOverlay
        window.show()
        _ = await loaded(page, title: "second")
        guard let contentView = window.window?.contentView,
              let overlay = CefTesting.beginChromeSwipe(in: window, forward: false)
        else {
            check("swipe: Chrome's history overlay can be driven", false)
            window.close()
            _ = await waitUntil { window.isClosed }
            return
        }
        let center = contentView.convert(NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY), to: contentView.superview)
        let hit = contentView.hitTest(center)
        check("page overlay: laid over the page, letting events through",
              pageOverlay.window === window.window && hit.map { !$0.isDescendant(of: pageOverlay) } ?? true,
              detail: "\(hit.map { NSStringFromClass(type(of: $0)) } ?? "nil")")
        CefTesting.updateChromeSwipe(overlay, amount: 0.4, finished: false)
        check("swipe: Chrome's progress reaches navigationGestureProgress",
              abs(page.navigationGestureProgress + 0.4) < 0.001, detail: "\(page.navigationGestureProgress)")
        check("swipe: Chromium's arrow stays hidden when turned off", !showsChromiumArrow(in: contentView))
        CefTesting.updateChromeSwipe(overlay, amount: 0.9, finished: true)
        check("swipe: Chrome's commit point is -1", page.navigationGestureProgress <= -1,
              detail: "\(page.navigationGestureProgress)")
        CefTesting.endChromeSwipe(overlay)
        check("swipe: progress returns to 0", page.navigationGestureProgress == 0)
        check("swipe: Chrome's render widget delegate can be asked", historySwipingAllowed(in: contentView) != nil)
        window.pageOverlay = nil
        check("page overlay: removed when cleared", pageOverlay.superview == nil)
        window.close()
        _ = await waitUntil { window.isClosed }

        var chromiumArrow = CefPage.Configuration()
        chromiumArrow.allowsBackForwardNavigationGestures = true
        let arrowPage = CefPage(url: URL(string: "selftest://app/second.html")!, configuration: chromiumArrow)
        let arrowWindow = CefWindow(page: arrowPage)
        arrowWindow.show()
        _ = await loaded(arrowPage, title: "second")
        if let contentView = arrowWindow.window?.contentView,
           let overlay = CefTesting.beginChromeSwipe(in: arrowWindow, forward: false) {
            CefTesting.updateChromeSwipe(overlay, amount: 0.4, finished: false)
            check("swipe: Chromium's arrow shows by default", showsChromiumArrow(in: contentView),
                  detail: "\(abs(arrowPage.navigationGestureProgress))")
            CefTesting.endChromeSwipe(overlay)
        }
        arrowWindow.close()
        _ = await waitUntil { arrowWindow.isClosed }

        let plain = CefPage(url: URL(string: "selftest://app/second.html")!)
        let plainWindow = CefWindow(page: plain)
        plainWindow.show()
        _ = await loaded(plain, title: "second")
        if let contentView = plainWindow.window?.contentView {
            check("swipe: off by default in windows",
                  historySwipingAllowed(in: contentView) == false,
                  detail: "\(String(describing: historySwipingAllowed(in: contentView)))")
        }
        plainWindow.close()
        _ = await waitUntil { plainWindow.isClosed }
    }

    /// Whether Chrome's history overlay (its swipe arrow) is in `view`'s
    /// window.
    @MainActor
    static func showsChromiumArrow(in view: NSView) -> Bool {
        func find(_ view: NSView) -> Bool {
            NSStringFromClass(type(of: view)).contains("HistoryOverlay") || view.subviews.contains(where: find)
        }
        return find(view.superview ?? view)
    }

    /// What Chrome's render widget delegate answers to
    /// `shouldAllowHistorySwiping`, or `nil` if it cannot be asked.
    @MainActor
    static func historySwipingAllowed(in view: NSView) -> Bool? {
        func find(_ view: NSView) -> NSView? {
            if NSStringFromClass(type(of: view)) == "RenderWidgetHostViewCocoa" { return view }
            return view.subviews.lazy.compactMap(find).first
        }
        guard let host = find(view.superview ?? view),
              let ivar = class_getInstanceVariable(type(of: host), "_responderDelegate")
                  ?? class_getInstanceVariable(type(of: host), "responderDelegate_"),
              let delegate = object_getIvar(host, ivar) as? NSObject
        else { return nil }
        let selector = NSSelectorFromString("shouldAllowHistorySwiping")
        guard let imp = class_getMethodImplementation(type(of: delegate), selector) else { return nil }
        typealias Getter = @convention(c) (NSObject, Selector) -> Bool
        return unsafeBitCast(imp, to: Getter.self)(delegate, selector)
    }
}
