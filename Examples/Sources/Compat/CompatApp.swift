import AppKit
@_spi(Testing) import CefKit
import CefPasskeys
import CefProtectedMedia
import OwnWindowCapture

/// Shows one page in one kind of host with one set of CefSwift features
/// turned on, for the web-compatibility matrix (`Scripts/compat-matrix.py`).
///
/// Launch arguments (read as user defaults):
///
/// - `-url <address>`: the page.
/// - `-host window|windowed|offscreen`: a Chrome-style `CefWindow`,
///   or a `CefWebView`-style view (Alloy), windowed or offscreen.
/// - `-preset default|page|embedded`: the `CefRuntime.Configuration` preset.
/// - `-features <name>,<name>`: `devtools` (a DevTools session with no
///   domain enabled), `runtime` (`Runtime.enable`), `page` (`Page.enable`),
///   `bridge`, `userscript`, `evaluate` (one `evaluateJavaScript` as the
///   page loads), `passkeys` (app-answered passkeys), `accessibility`
///   (offscreen accessibility tree from the start), `systemaudio` and
///   `systemvideo` (`services.systemMediaDecoders` `.audio` and `.video`),
///   `fairplay` (CefProtectedMedia's `CefFairPlay` for the page's origin).
/// - `-wait <seconds>`: how long to show the page (default 12).
/// - `-capture <path.png>`: where to save a screenshot of the window, taken
///   with `screencapture` from outside the page, when the time is up.
/// - `-cacheDirectory <path>`: Chromium's data directory.
/// - `-switches name=value,…`: more Chromium switches, such as
///   `autoplay-policy=no-user-gesture-required`.
/// - `-printValue <script>`: evaluates the script when the time is up,
///   awaiting a promise, and prints `compat value <JSON>`.
/// - `-script <path.js>`: a script evaluated in the page when the time is
///   up, before the screenshot; its result is printed as `compat script
///   <result>`. For pages that need a step, such as typing an address
///   into a sign-in form.
///
/// It prints `compat window <number>` once the window is up and
/// `compat done` before quitting.
@main
@MainActor
enum CompatApp {
    static let defaults = UserDefaults.standard
    static var window: NSWindow?
    static var pageWindow: CefWindow?
    static var page: CefPage!
    static let bridge = CefBridge(name: "compatBridge")
    static let fairPlay = CefFairPlay(origins: [])

    static var features: Set<String> {
        Set((defaults.string(forKey: "features") ?? "").split(separator: ",").map(String.init))
    }

    static func main() {
        setvbuf(stdout, nil, _IONBF, 0)
        CefApplication.install()
        var configuration: CefRuntime.Configuration
        switch defaults.string(forKey: "preset") {
        case "chrome": configuration = .chrome
        case "embedded": configuration = .embedded
        default: configuration = CefRuntime.Configuration()
        }
        configuration.isOffscreenRenderingEnabled = defaults.string(forKey: "host") == "offscreen"
        if let path = defaults.string(forKey: "cacheDirectory") {
            configuration.rootCacheDirectory = URL(fileURLWithPath: path, isDirectory: true)
        }
        configuration.preferences["browser.confirm_to_quit"] = false
        if features.contains("systemaudio") {
            configuration.services.systemMediaDecoders.insert(.audio)
        }
        if features.contains("systemvideo") {
            configuration.services.systemMediaDecoders.insert(.video)
        }
        for entry in (defaults.string(forKey: "switches") ?? "").split(separator: ",") {
            let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
            configuration.extraCommandLineSwitches[parts[0]] = .some(parts.count > 1 ? parts[1] : nil)
        }
        do {
            try CefRuntime.shared.initialize(configuration: configuration)
        } catch {
            print("compat failed: \(error)")
            exit(1)
        }

        let url = URL(string: defaults.string(forKey: "url") ?? "about:blank")!
        if features.contains("fairplay"), let scheme = url.scheme, let host = url.host {
            fairPlay.origins = ["\(scheme)://\(host)"]
            fairPlay.delegate = CompatDelegate.shared
            fairPlay.install(in: .default)
        }
        var pageConfiguration = CefPage.Configuration()
        if features.contains("bridge") {
            bridge.handle("ping") { (_: CefJSON) in "pong" }
            pageConfiguration.bridges = [bridge]
        }
        if features.contains("userscript") {
            pageConfiguration.userScripts = [CefUserScript(source: "addEventListener('DOMContentLoaded', () => { document.documentElement.dataset.compat = '1'; });")]
        }
        if features.contains("passkeys") {
            pageConfiguration.attachments = [CefPasskeyController(policy: .app(CefInMemoryPasskeyStore()))]
        }
        if features.contains("accessibility") {
            pageConfiguration.offscreenAccessibility = .enabled
        }

        let frame = NSRect(x: 60, y: 60, width: 1280, height: 900)
        switch defaults.string(forKey: "host") ?? "window" {
        case "windowed", "offscreen":
            let offscreen = defaults.string(forKey: "host") == "offscreen"
            if offscreen { pageConfiguration.rendering = .offscreen }
            page = CefPage(url: url, configuration: pageConfiguration, delegate: CompatDelegate.shared)
            let window = NSWindow(
                contentRect: frame, styleMask: [.titled, .resizable, .closable, .miniaturizable],
                backing: .buffered, defer: false)
            window.title = "Compat"
            let view: NSView
            if offscreen {
                let offscreenView = CefOffscreenPageView(page: page)
                view = offscreenView
            } else {
                let windowedView = CefWindowedPageView(page: page)
                view = windowedView
            }
            view.frame = window.contentView!.bounds
            view.autoresizingMask = [.width, .height]
            window.contentView!.addSubview(view)
            if offscreen { window.makeFirstResponder(view) }
            window.makeKeyAndOrderFront(nil)
            self.window = window
        default:
            page = CefPage(url: url, configuration: pageConfiguration, delegate: CompatDelegate.shared)
            var windowConfiguration = CefWindow.Configuration()
            windowConfiguration.frame = frame
            let pageWindow = CefWindow(page: page, configuration: windowConfiguration)
            pageWindow.show()
            self.pageWindow = pageWindow
        }
        NSApp.activate()

        Task { await run() }
        NSApp.run()
    }

    static func run() async {
        let features = features
        try? await page.ready()
        if features.contains("devtools") {
            _ = try? await page.devTools.send("Browser.getVersion")
        }
        if features.contains("runtime") {
            _ = try? await page.devTools.send("Runtime.enable")
        }
        if features.contains("page") {
            _ = try? await page.devTools.send("Page.enable")
        }
        if features.contains("evaluate") {
            // A page that keeps its renderer busy must not hold up the reading.
            _ = try? await page.evaluateJavaScript("1 + 1", timeout: .seconds(10))
        }
        // The window number, for a screenshot from outside the app.
        for _ in 0..<100 {
            if let number = (window ?? pageWindow?.window)?.windowNumber, number > 0 {
                print("compat window \(number)")
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let wait = defaults.double(forKey: "wait")
        try? await Task.sleep(for: .seconds(wait > 0 ? wait : 12))
        if let path = defaults.string(forKey: "script"),
           let source = try? String(contentsOfFile: path, encoding: .utf8) {
            do {
                let result = try await page.evaluateJavaScript(source, timeout: .seconds(60))
                print("compat script \(result.stringValue ?? result.text)")
            } catch {
                print("compat script failed: \(error)")
            }
        }
        if let path = defaults.string(forKey: "capture"), let captured = window ?? pageWindow?.window {
            if let image = await OwnWindowCapture.image(of: captured) {
                OwnWindowCapture.writePNG(image, to: URL(fileURLWithPath: path))
            } else {
                print("compat capture failed: \(OwnWindowCapture.unavailableReason ?? "no picture of the window")")
            }
        }
        if let script = defaults.string(forKey: "printValue") {
            do {
                let value = try await page.evaluateJavaScript(script, timeout: .seconds(120))
                print("compat value \(value.text)")
            } catch {
                print("compat value error \(error)")
            }
        }
        print("compat done")
        page.close(force: true)
        pageWindow?.close()
        window?.close()
        NSApp.terminate(nil)
        // Chromium may wait on pages; never linger.
        try? await Task.sleep(for: .seconds(15))
        exit(0)
    }
}

/// Reports renderer crashes, which would spoil a reading.
@MainActor
final class CompatDelegate: CefPageDelegate {
    static let shared = CompatDelegate()

    func page(_ page: CefPage, renderProcessDidTerminate reason: CefTerminationReason) {
        print("compat renderer terminated: \(reason)")
    }
}

extension CompatDelegate: CefFairPlayDelegate {
    func fairPlay(_ fairPlay: CefFairPlay, page: CefPage, didFail error: CefFairPlayError) {
        print("compat fairplay failed: \(error)")
    }

    func fairPlay(_ fairPlay: CefFairPlay, page: CefPage, didChangePlaying isPlaying: Bool) {
        print("compat fairplay playing: \(isPlaying)")
    }
}
