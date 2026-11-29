import AppKit
import CefKit
import SelfTestKit

// What happens to a script's `window.open` without a user gesture, per
// runtime style: Chromium's popup blocker stops it before the delegate in
// both (measured with CEF 156), unless the popups site setting allows it;
// then the default window-open decision denies it in Alloy style.
extension SelfTest {
    @MainActor
    private final class WindowOpenRecorder: CefPageDelegate {
        var requests: [CefWindowOpenRequest] = []

        func page(_ page: CefPage, decideWindowOpenFor request: CefWindowOpenRequest) -> CefWindowOpenDecision {
            requests.append(request)
            return .default(for: request)
        }
    }

    package static func popupBlockingChecks() async {
        guard let server = try? await LocalServer.start() else {
            skip("popups: gesture-less window.open", because: "the local server could not start", .environment)
            return
        }
        let page = URL(string: "http://127.0.0.1:\(server.port)/page")!
        let target = "http://127.0.0.1:\(server.port)/status"
        // Window activation can leave a transient gesture. Wait for it to
        // expire so each request actually exercises Chromium's popup policy.
        let script = """
            new Promise(resolve => {
              const attempt = () => {
                if (navigator.userActivation.isActive) {
                  setTimeout(attempt, 50);
                  return;
                }
                window.open('\(target)');
                resolve(true);
              };
              attempt();
            })
            """
        func requestWithoutGesture(_ page: CefPage) async -> Bool {
            (try? await page.evaluateJavaScript(script, timeout: .seconds(10)).boolValue) == true
        }

        // Both runtime styles run Chromium's popup blocker before the
        // delegate is asked; with the popups site setting allowed, the
        // delegate sees the request, without a gesture.
        let settings = CefProfile.default.siteSettings
        let origin = URL(string: "http://127.0.0.1:\(server.port)")!
        settings.reset(origin: origin)
        defer { settings.reset(origin: origin) }

        // Alloy style: and the default denies it, so the page stays.
        let alloy = CefPage(url: page)
        let alloyRecorder = WindowOpenRecorder()
        alloy.delegate = alloyRecorder
        let view = hostWindowed(alloy)
        if await loaded(alloy, title: "page") {
            let attemptedBlockedPopup = await requestWithoutGesture(alloy)
            try? await Task.sleep(for: .milliseconds(1500))
            check("popups: Alloy — Chromium's popup blocker stops a gesture-less window.open before the delegate",
                  attemptedBlockedPopup && alloyRecorder.requests.isEmpty && alloy.url?.path == "/page",
                  detail: "\(alloyRecorder.requests.count) requests")
            settings.set(.allow, for: .popups, origin: origin)
            let attemptedAllowedPopup = await requestWithoutGesture(alloy)
            _ = await waitUntil(timeout: .seconds(3)) { !alloyRecorder.requests.isEmpty }
            try? await Task.sleep(for: .milliseconds(500))
            check("popups: Alloy — with the popups setting allowed, the delegate sees it, and the default keeps the page",
                  attemptedAllowedPopup && alloyRecorder.requests.first?.hasUserGesture == false && alloy.url?.path == "/page"
                      && alloy.title == "page",
                  detail: "\(alloyRecorder.requests.count) requests, at \(alloy.url?.absoluteString ?? "-")")
            settings.reset(origin: origin)
        } else {
            check("popups: Alloy page loads", false, detail: alloy.title)
        }
        await closeHosted(alloy, view)

        // Chrome style: Chromium's popup blocker stops it before the
        // delegate unless the popups site setting allows it.
        let chrome = CefPage(url: page)
        let chromeRecorder = WindowOpenRecorder()
        chrome.delegate = chromeRecorder
        let window = CefWindow(page: chrome)
        var popups: [CefWindow] = []
        window.onPopup = { popup in popups.append(popup) }
        window.show()
        defer { for popup in popups { popup.close() } }
        if await loaded(chrome, title: "page") {
            let attemptedBlockedPopup = await requestWithoutGesture(chrome)
            try? await Task.sleep(for: .milliseconds(1500))
            check("popups: Chrome style — Chromium's popup blocker stops a gesture-less window.open before the delegate",
                  attemptedBlockedPopup && chromeRecorder.requests.isEmpty && popups.isEmpty && chrome.url?.path == "/page",
                  detail: "\(chromeRecorder.requests.count) requests, \(popups.count) popups")

            // The recipe for an app that wants to see such popups: allow
            // the site setting, then decide in decideWindowOpenFor.
            settings.set(.allow, for: .popups, origin: origin)
            let attemptedAllowedPopup = await requestWithoutGesture(chrome)
            _ = await waitUntil(timeout: .seconds(3)) { !chromeRecorder.requests.isEmpty }
            check("popups: Chrome style — with the popups setting allowed, the delegate sees it, without a gesture",
                  attemptedAllowedPopup && chromeRecorder.requests.first?.hasUserGesture == false,
                  detail: "\(chromeRecorder.requests.count) requests, CEF gesture \(String(describing: chromeRecorder.requests.first?.hasUserGesture))")
        } else {
            check("popups: Chrome-style page loads", false, detail: chrome.title)
        }
        window.close()
        _ = await waitUntil { window.isClosed }
        for popup in popups { popup.close() }
        _ = await waitUntil { popups.allSatisfy(\.isClosed) }
    }
}
