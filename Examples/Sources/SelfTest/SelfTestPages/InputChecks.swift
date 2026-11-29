import AppKit
import CefKit
import SelfTestKit

/// CEF's portable input events (`send_mouse_event`, `send_keyboard_event`,
/// `send_wheel_event`, `send_gesture_event`): the same calls drive a
/// windowed, a Chrome-style and an offscreen page.
extension SelfTest {
    package static func inputChecks() async {
        let host = "input.cefswift.test"
        CefRuntime.shared.registerSchemeHandler(scheme: "https", domain: host, handler: InputCheckPage())
        defer { CefRuntime.shared.removeSchemeHandler(scheme: "https", domain: host) }
        let url = URL(string: "https://\(host)/")!

        await expect("input: an NSEvent converts with Chromium's key mapping") {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0),
                let converted = CefKeyboardInputEvent(event)
            else { return (false, "no event") }
            let expected = CefKeyboardInputEvent.Key("a")
            return (converted.key.domCode == expected.domCode && converted.windowsKeyCode == 0x41,
                    "code \(converted.key.domCode), key \(converted.key.domKey), vk \(converted.windowsKeyCode ?? -1)")
        }

        for mode in ["windowed", "Chrome style", "offscreen"] {
            await inputChecks(url: url, mode: mode)
        }
    }

    private static func inputChecks(url: URL, mode: String) async {
        var configuration = CefPage.Configuration()
        if mode == "offscreen" { configuration.rendering = .offscreen }
        let page = CefPage(url: url, configuration: configuration)
        var view: NSView?
        var cefWindow: CefWindow?
        switch mode {
        case "offscreen": view = hostOffscreen(page)
        case "windowed": view = hostWindowed(page)
        default:
            cefWindow = CefWindow(page: page)
            cefWindow?.show()
        }
        defer {
            page.close(force: true)
            view?.removeFromSuperview()
            cefWindow?.close()
        }
        guard await loaded(page, title: "input") else {
            check("input (\(mode)): page loads", false, detail: page.title)
            return
        }
        page.hostViewDidBecomeKey()
        func value(_ script: String) async -> CefJSON? { try? await page.evaluateJavaScript(script) }
        // Chromium routes input by hit-testing what the page has drawn:
        // events sent before its first frames are dropped.
        _ = await value("new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(0))))")

        // A click focuses the field and reports where it landed.
        page.click(at: CGPoint(x: 60, y: 30))
        let clicked = await waitUntilAsync(timeout: .seconds(3)) {
            await value("document.activeElement?.id ?? ''") == .string("field")
        }
        let clickLog = await value("log.filter(e => e.startsWith('mouse')).join(' ')")?.stringValue ?? ""
        check("input (\(mode)): a click focuses the field it lands on", clicked && clickLog.contains("mousedown 60,30"),
              detail: clickLog)

        // Typing, a named key and the keys' DOM identity.
        let started = ContinuousClock.now
        let sentAt = Date().timeIntervalSince1970 * 1000
        page.typeText("Hi! 1")
        page.press(.backspace)
        let typed = await waitUntilAsync(timeout: .seconds(3)) {
            await value("document.getElementById('field').value") == .string("Hi! ")
        }
        let elapsed = ContinuousClock.now - started
        if ProcessInfo.processInfo.environment["SELFTEST_TIMINGS"] != nil {
            // From the first event sent to the field's last `input` event,
            // on the wall clock both processes share.
            let last = await value("lastInput")?.doubleValue ?? 0
            print(String(format: "TIMING input (%@): 6 key presses (17 events) until the last input event: %.1f ms",
                         mode, last - sentAt))
        }
        let keys = await value("log.filter(e => e.startsWith('keydown')).join(' ')")?.stringValue ?? ""
        check("input (\(mode)): typed text and Backspace edit the field",
              typed && keys.contains("keydown KeyH H 72 shift") && keys.contains("keydown Digit1 ! 49 shift")
                && keys.contains("keydown Backspace Backspace 8"),
              detail: "\(await value("document.getElementById('field').value") ?? .null) in \(elapsed); \(keys)")

        // A shortcut: Command-A reaches the page's listeners with the
        // modifier, and types nothing.
        page.press(CefKeyboardInputEvent.Key("a"), modifiers: [.command])
        let shortcut = await waitUntilAsync(timeout: .seconds(3)) {
            await value("log.includes('keydown KeyA a 65 meta')") == .bool(true)
        }
        let unchanged = await value("document.getElementById('field').value")
        check("input (\(mode)): Command-A is a shortcut, not text", shortcut && unchanged == .string("Hi! "),
              detail: "\(unchanged ?? .null); \(await value("log.slice(-2).join(' ')")?.stringValue ?? "")")

        // A wheel scroll moves the page.
        let scrollSentAt = Date().timeIntervalSince1970 * 1000
        page.scroll(at: CGPoint(x: 200, y: 200), by: CGVector(dx: 0, dy: -300))
        let scrolled = await waitUntilAsync(timeout: .seconds(3)) {
            (await value("scrollY")?.doubleValue ?? 0) > 100
        }
        if ProcessInfo.processInfo.environment["SELFTEST_TIMINGS"] != nil {
            let first = await value("firstScroll")?.doubleValue ?? 0
            print(String(format: "TIMING input (%@): a wheel event until the first scroll event: %.1f ms", mode, first - scrollSentAt))
        }
        check("input (\(mode)): a wheel event scrolls the page", scrolled,
              detail: "scrollY \(await value("scrollY") ?? .null)")

        // A touchscreen tap clicks. The wheel's scroll animates on the
        // compositor and can outlive a `scrollTo` from the page: on a slow
        // Mac it moved the page back down after scrollY read 0, and the
        // tap landed beside the button. So the page waits for the
        // animation's `scrollend`, returns to the top, and stays there for
        // ten frames before the tap.
        let settled = await value("""
            new Promise(resolve => {
              const settle = () => {
                scrollTo({ top: 0, behavior: 'instant' });
                let frames = 0;
                const frame = () => {
                  frames = scrollY === 0 ? frames + 1 : 0;
                  if (scrollY !== 0) scrollTo({ top: 0, behavior: 'instant' });
                  frames >= 10 ? resolve(true) : requestAnimationFrame(frame);
                };
                requestAnimationFrame(frame);
              };
              if (lastScrollEnd >= lastScroll) return settle();
              const timer = setTimeout(settle, 1500);
              addEventListener('scrollend', () => { clearTimeout(timer); settle(); }, { once: true });
            })
            """)
        page.send(CefGestureInputEvent(.tapDown, at: CGPoint(x: 260, y: 30), device: .touchscreen))
        page.send(CefGestureInputEvent(.tap, at: CGPoint(x: 260, y: 30), device: .touchscreen))
        let tapped = await waitUntilAsync(timeout: .seconds(3)) {
            await value("log.includes('button click')") == .bool(true)
        }
        check("input (\(mode)): a tap gesture clicks a button", tapped,
              detail: "settled \(settled ?? .null); " + (await value("log.slice(-6).join('; ')")?.stringValue ?? ""))
    }
}

/// A field, a button and a tall page, logging the events they get.
struct InputCheckPage: CefSchemeHandler {
    package func response(for request: CefSchemeRequest) async -> CefSchemeResponse {
        let html = """
            <!doctype html><title>input</title>
            <style>body { margin: 0; height: 4000px } input { position: absolute; left: 10px; top: 10px; width: 200px; height: 40px }
            button { position: absolute; left: 230px; top: 10px; width: 60px; height: 40px }</style>
            <input id="field"><button id="button">B</button>
            <script>
            const log = [];
            const where = e => `${e.clientX},${e.clientY}${e.target.id ? ' ' + e.target.id : ''}${scrollY ? ' scrolled ' + scrollY : ''}`;
            addEventListener('mousedown', e => log.push(`mousedown ${where(e)}`), true);
            addEventListener('mouseup', e => log.push(`mouseup ${where(e)}`), true);
            addEventListener('click', e => log.push(`click ${where(e)}`), true);
            addEventListener('keydown', e => log.push(`keydown ${e.code} ${e.key} ${e.keyCode}${e.shiftKey ? ' shift' : ''}${e.metaKey ? ' meta' : ''}`), true);
            document.getElementById('button').addEventListener('click', () => log.push('button click'));
            const now = () => performance.timeOrigin + performance.now();
            var lastInput = 0, firstScroll = 0, lastScroll = 0, lastScrollEnd = 0;
            addEventListener('input', () => { lastInput = now(); }, true);
            addEventListener('scroll', () => { firstScroll ||= now(); lastScroll = now(); });
            addEventListener('scrollend', () => { lastScrollEnd = now(); });
            </script>
            """
        return CefSchemeResponse(mimeType: "text/html", body: Data(html.utf8))
    }
}
