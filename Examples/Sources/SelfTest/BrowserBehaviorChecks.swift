import AppKit
import CefSwiftUI

/// Checks of what a page built on `CefWindow` relies on: popups,
/// closing in awkward moments, downloads, `beforeunload`, load errors,
/// renderer crashes and Chromium's own pages.
extension SelfTest {
    static func browserBehaviorChecks() async {
        await bridgeRoundTripChecks()
        await popupChecks()
        await closingChecks()
        await downloadChecks()
        await leavingChecks()
        await loadFailureChecks()
        await rendererCrashChecks()
        await settingsPageChecks()
        // "Hold ⌘Q to Quit" is an application-wide setting, not a profile's.
        check("preference: configured application-wide preference applied",
              CefRuntime.shared.preferences.value(named: "browser.confirm_to_quit")?.boolValue == false,
              detail: "\(String(describing: CefRuntime.shared.preferences.value(named: "browser.confirm_to_quit")))")
    }

    // MARK: Bridge, as the Gallery uses it

    static func bridgeRoundTripChecks() async {
        var total = 0
        let counter = CefBridge(name: "counter")
        counter.handle("increment") { (amount: Int) -> Int in
            total += amount
            return total
        }
        var configuration = CefPage.Configuration()
        configuration.bridges = [counter]
        let page = CefPage(url: URL(string: "selftest://edge/tab.html")!, configuration: configuration)
        let window = CefWindow(page: page)
        window.show()
        _ = await loaded(page, title: "tab")
        await expect("bridge: typed round trip in a Chrome-style window") {
            let first = try await page.evaluateJavaScript("counter.increment(1)").intValue
            let second = try await page.evaluateJavaScript("counter.increment(10)").intValue
            return first == 1 && second == 11 && total == 11
        }
        window.close()
        _ = await waitUntil { window.isClosed }
    }

    // MARK: Popups

    static func popupChecks() async {
        let page = CefPage(url: URL(string: "selftest://edge/opener.html")!)
        let opener = CefWindow(page: page)
        var popups: [CefWindow] = []
        opener.onPopup = { popup in
            popups.append(popup)
            if let parent = opener.window, let panel = popup.window {
                parent.addChildWindow(panel, ordered: .above)
            }
            popup.onClose = { [weak parent = opener.window, weak panel = popup.window] in
                if let panel { parent?.removeChildWindow(panel) }
            }
            popup.show()
        }
        opener.show()
        _ = await loaded(page, title: "opener")

        await expect("popup: requested size is reported") {
            try await page.evaluateJavaScript("window.__popup = window.open('popup.html', 'p', 'width=420,height=360'); 0", userGesture: true)
            guard await waitUntil(timeout: .seconds(5), { popups.count == 1 }) else { return false }
            return popups[0].page.popupFeatures?.size == CGSize(width: 420, height: 360)
        }
        check("popup: is a child window of its opener",
              popups.first?.window.map { opener.window?.childWindows?.contains($0) == true } == true)
        await expect("popup: page calling window.close() closes it") {
            guard let popup = popups.first else { return false }
            _ = await waitUntil { popup.page.title == "popup" }
            // Run without awaiting a result: the close may come before an
            // evaluation's reply, which the closing page then fails.
            popup.page.executeJavaScript("window.close()")
            return await waitUntil { popup.isClosed }
        }
        check("popup: leaves its opener's child windows", opener.window?.childWindows?.isEmpty != false)

        await expect("popup: closing the opener with a popup open is clean") {
            try await page.evaluateJavaScript("window.open('popup.html', 'q', 'width=300,height=200'); 0", userGesture: true)
            guard await waitUntil(timeout: .seconds(5), { popups.count == 2 }) else { return false }
            let popup = popups[1]
            opener.close()
            guard await waitUntil({ opener.isClosed && page.state == .closed }) else { return false }
            // Chromium keeps a popup when its opener goes; the app decides.
            popup.close()
            return await waitUntil { popup.isClosed }
        }
    }

    // MARK: Closing

    static func closingChecks() async {
        let slow = CefPage(url: URL(string: "selftest://edge/slow.html")!)
        let loading = CefWindow(page: slow)
        loading.show()
        _ = await waitUntil(timeout: .seconds(3)) { slow.isLoading }
        loading.close()
        check("closing: a window still loading closes", await waitUntil { loading.isClosed && slow.state == .closed })

        let windows = (0..<8).map { index in
            CefWindow(page: CefPage(url: URL(string: "selftest://edge/tab.html?\(index)")!))
        }
        windows.forEach { $0.show() }
        check("closing: many tabs opened at once all load",
              await waitUntil { windows.allSatisfy { $0.page.title == "tab" } })
        windows.forEach { $0.close() }
        check("closing: many tabs closed at once", await waitUntil { windows.allSatisfy(\.isClosed) })
    }

    // MARK: Downloads

    static func downloadChecks() async {
        // Chromium downloads only from network schemes, so these come from a
        // local server.
        guard let server = try? await LocalServer.start() else {
            skip("download", because: "could not start a local HTTP server", .environment)
            return
        }
        defer { server.stop() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cefswift-selftest-downloads-\(getpid())")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = "http://127.0.0.1:\(server.port)"
        let recorder = Recorder()
        recorder.downloadDestination = directory
        // A profile of its own, so its policy and download list are the checks' alone.
        let profile = CefProfile.incognito()
        // Downloads are the profile's: its delegate decides where they go.
        profile.delegate = recorder
        var configuration = CefPage.Configuration()
        configuration.profile = profile
        let page = CefPage(url: URL(string: "selftest://edge/tab.html")!, configuration: configuration, delegate: recorder)
        let window = CefWindow(page: page)
        window.show()
        _ = await loaded(page, title: "tab")
        func download(named name: String) -> CefDownload? { page.downloads.last { $0.url?.lastPathComponent == name } }
        func describe() -> String {
            page.downloads.map { "\($0.suggestedFilename) \($0.state) \($0.fileURL?.path ?? "-")" }.joined(separator: "; ")
        }

        check("download: the profile's policy starts as the Downloads folder", profile.downloadPolicy == .downloadsFolder)
        // The profile delegate's decision wins over the policy.
        profile.downloadPolicy = .disabled
        page.load(URL(string: "\(base)/report.txt")!)
        check("download: attachment is saved where the delegate says", await waitUntil {
            download(named: "report.txt")?.state == .completed
                && download(named: "report.txt")?.fileURL?.deletingLastPathComponent().lastPathComponent == directory.lastPathComponent
        }, detail: describe())
        check("download: page stays put", page.title == "tab")
        if let report = download(named: "report.txt") {
            check("download: the item has its name, type, size and progress",
                  report.suggestedFilename == "report.txt" && report.mimeType == "text/plain"
                      && report.receivedBytes == 2048 * 9 && report.fractionCompleted == 1 && !report.canResume,
                  detail: "\(report.suggestedFilename) \(report.mimeType) \(report.receivedBytes) \(String(describing: report.fractionCompleted))")
            check("download: the profile lists it, and its browser",
                  profile.downloads.contains { $0 === report } && report.page === page)
        }

        recorder.downloadDestination = nil
        page.load(URL(string: "\(base)/denied.txt")!)
        check("download: denied download is cancelled", await waitUntil {
            download(named: "denied.txt")?.state == .cancelled
        }, detail: describe())

        // Without a decision of the profile delegate's, the profile's policy applies.
        recorder.followsDownloadPolicy = true
        defer { recorder.followsDownloadPolicy = false }
        let policyFolder = directory.appendingPathComponent("policy", isDirectory: true)
        try? FileManager.default.createDirectory(at: policyFolder, withIntermediateDirectories: true)
        try? Data("taken".utf8).write(to: policyFolder.appendingPathComponent("policy.txt"))
        profile.downloadPolicy = .folder(policyFolder)
        page.load(URL(string: "\(base)/policy.txt")!)
        check("download: the policy's folder is used, and a taken name is numbered", await waitUntil {
            download(named: "policy.txt")?.state == .completed
                && download(named: "policy.txt")?.fileURL?.lastPathComponent == "policy (1).txt"
        }, detail: describe())
        profile.downloadPolicy = .disabled
        page.load(URL(string: "\(base)/disabled.txt")!)
        check("download: a disabled policy cancels", await waitUntil {
            download(named: "disabled.txt")?.state == .cancelled
        }, detail: describe())

        // Asking shows the save panel as a sheet; cancelling it cancels the download.
        profile.downloadPolicy = .ask
        page.load(URL(string: "\(base)/asked.txt")!)
        let hostWindow = page.hostWindow
        _ = await waitUntil(timeout: .seconds(10)) { hostWindow?.attachedSheet is NSSavePanel }
        let panel = hostWindow?.attachedSheet as? NSSavePanel
        check("download: asking shows a save panel named for the file", panel?.nameFieldStringValue == "asked.txt",
              detail: "\(String(describing: hostWindow?.attachedSheet))")
        panel?.cancel(nil)
        check("download: cancelling the panel cancels the download", await waitUntil {
            download(named: "asked.txt")?.state == .cancelled
        }, detail: describe())

        window.close()
        _ = await waitUntil { window.isClosed }
    }

    // MARK: beforeunload

    static func leavingChecks() async {
        let recorder = Recorder()
        let page = CefPage(url: URL(string: "selftest://edge/leave.html")!, delegate: recorder)
        let window = CefWindow(page: page)
        window.show()
        _ = await loaded(page, title: "leave")
        // beforeunload needs the page to have seen a user gesture.
        _ = try? await page.evaluateJavaScript("document.body.click(); 0", userGesture: true)

        recorder.leavesPage = false
        window.close()
        check("beforeunload: the delegate is asked on close", await waitUntil { recorder.leaveRequests == 1 })
        try? await Task.sleep(for: .milliseconds(500))
        check("beforeunload: staying keeps the window open", !window.isClosed && page.state == .live)

        recorder.leavesPage = true
        window.close()
        check("beforeunload: leaving closes the window", await waitUntil { window.isClosed })
    }

    // MARK: Load errors

    static func loadFailureChecks() async {
        let recorder = Recorder()
        let page = CefPage(url: URL(string: "https://nonexistent.invalid/")!, delegate: recorder)
        let window = CefWindow(page: page)
        window.show()
        check("load error: reported through didFailLoad",
              await waitUntil { recorder.loadErrors.contains { !$0.isCancellation } },
              detail: "\(recorder.loadErrors)")
        window.close()
        _ = await waitUntil { window.isClosed }
    }

    // MARK: Renderer crashes

    static func rendererCrashChecks() async {
        let recorder = Recorder()
        let page = CefPage(url: URL(string: "selftest://edge/tab.html")!, delegate: recorder)
        let window = CefWindow(page: page)
        window.show()
        _ = await loaded(page, title: "tab")
        page.load(URL(string: "chrome://crash")!)
        check("renderer crash: delegate is told", await waitUntil { !recorder.terminations.isEmpty })
        page.load(URL(string: "selftest://edge/tab.html?again")!)
        check("renderer crash: loading again recovers", await waitUntil {
            page.title == "tab" && page.url?.query() == "again"
        }, detail: page.title)
        window.close()
        _ = await waitUntil { window.isClosed }
    }

    // MARK: Chromium's settings

    /// Mirrors part of `ChromiumPages.settingsStyle` in the
    /// Browser example. The appearance page's rows live in a component that
    /// sets its own `adoptedStyleSheets` after attaching its shadow root.
    static let settingsStyles = """
        #about-menu, a[href="/people"], a[href="/syncSetup"], a[href="/defaultBrowser"],
        settings-people-page-index, settings-default-browser-page,
        settings-about-page #updateStatusMessage, settings-about-page #relaunch,
        #themeRow, settings-toggle-button[pref-key="browser.show_home_button"], .cr-row:has(> #tabStripPosition)
        { display: none !important }
        """

    static func settingsPageChecks() async {
        var configuration = CefPage.Configuration()
        configuration.userScripts = [.styleSheet(settingsStyles, matching: ["chrome://settings/*"])]
        let page = CefPage(url: URL(string: "chrome://settings/")!, configuration: configuration)
        let window = CefWindow(page: page)
        window.show()
        _ = await waitUntil { page.title == "Settings" && !page.isLoading }
        let visibility = """
            (() => {
              const deepAll = (sel, root = document) => [...root.querySelectorAll(sel)].concat(
                ...[...root.querySelectorAll('*')].filter(e => e.shadowRoot).map(e => deepAll(sel, e.shadowRoot)));
              const shown = sel => deepAll(sel).some(e => e.getClientRects().length > 0);
              return [shown('#about-menu'), shown('a[href="/people"]'), shown('a[href="/defaultBrowser"]'),
                      shown('a[href="/appearance"]'), shown('settings-people-page-index')].join();
            })()
            """
        _ = await waitUntilAsync {
            (try? await page.evaluateJavaScript(visibility).stringValue)?.contains("true") == true
        }
        let shown = (try? await page.evaluateJavaScript(visibility).stringValue) ?? ""
        check("settings: About, You and Google and Default browser are hidden; the rest shows",
              shown == "false,false,false,true,false", detail: shown)

        // Components that assign their own adoptedStyleSheets keep the sheet.
        page.load(URL(string: "chrome://settings/appearance")!)
        let appearance = """
            (() => {
              const deepAll = (sel, root = document) => [...root.querySelectorAll(sel)].concat(
                ...[...root.querySelectorAll('*')].filter(e => e.shadowRoot).map(e => deepAll(sel, e.shadowRoot)));
              const shown = sel => deepAll(sel).some(e => e.getClientRects().length > 0);
              return [shown('#themeRow'), shown('settings-toggle-button[pref-key="browser.show_home_button"]'),
                      shown('#tabStripPosition'), shown('#zoomLevel')].join();
            })()
            """
        _ = await waitUntilAsync {
            (try? await page.evaluateJavaScript(appearance).stringValue)?.hasSuffix("true") == true
        }
        let appearanceShown = (try? await page.evaluateJavaScript(appearance).stringValue) ?? ""
        check("settings: styles reach components that set their own adoptedStyleSheets",
              appearanceShown == "false,false,false,true", detail: appearanceShown)

        // The password manager link opens a tab Chromium creates itself.
        var opened: [URL] = []
        var sawChromiumWindow = false
        CefRuntime.shared.onChromeTab = { opened.append($0.url); return .close }
        defer { CefRuntime.shared.onChromeTab = nil }
        page.load(URL(string: "chrome://settings/autofill")!)
        _ = await waitUntil { page.title.contains("Autofill") && !page.isLoading }
        let ours = Set(CefWindow.all.compactMap(\.window).map(ObjectIdentifier.init))
        func lookForChromiumWindow() {
            sawChromiumWindow = sawChromiumWindow || NSApp.windows.contains {
                $0.isVisible && $0.alphaValue > 0.05 && $0.styleMask.contains(.titled) && $0.parent == nil
                    && $0 !== SelfTest.window && !ours.contains(ObjectIdentifier($0))
            }
        }
        // The row can be there before the page handles clicks on it, so a
        // click may do nothing: click again, but only while nothing has
        // happened. A second click once Chromium is opening the tab makes it
        // show that tab's window (the password manager is a singleton tab,
        // which a click brings to the front).
        let windowsBefore = Set(NSApp.windows.map(ObjectIdentifier.init))
        func requested() -> Bool {
            !opened.isEmpty || NSApp.windows.contains { !windowsBefore.contains(ObjectIdentifier($0)) }
        }
        var clicks = 0
        let arrived = await waitUntilAsync(timeout: .seconds(20)) {
            if !requested() {
                let clicked = (try? await page.evaluateJavaScript("""
                    (() => {
                      const deepAll = (sel, root = document) => [...root.querySelectorAll(sel)].concat(
                        ...[...root.querySelectorAll('*')].filter(e => e.shadowRoot).map(e => deepAll(sel, e.shadowRoot)));
                      const row = deepAll('#passwordManagerButton')[0];
                      if (row) row.click();
                      return !!row;
                    })()
                    """).boolValue) == true
                guard clicked else { return false }
                clicks += 1
            }
            return await waitUntil(timeout: .seconds(6)) {
                lookForChromiumWindow()
                return !opened.isEmpty
            }
        }
        check("Chromium's own tab is handed over", arrived && opened.first?.host() == "password-manager",
              detail: "\(opened), \(clicks) click(s)")
        _ = await waitUntil(timeout: .milliseconds(500)) {
            lookForChromiumWindow()
            return false
        }
        check("Chromium's own tab never shows its window", !sawChromiumWindow, detail: "\(clicks) click(s)")
        window.close()
        _ = await waitUntil { window.isClosed }
    }
}

/// Records what a page reports and answers its questions, and, as a
/// profile's delegate, where its downloads go.
@MainActor
final class Recorder: CefPageDelegate, CefProfileDelegate {
    var downloadDestination: URL?
    /// Leaves downloads to the profile's policy instead of ``downloadDestination``.
    var followsDownloadPolicy = false
    var leavesPage = true
    var credential: CefCredential?
    /// Answers to give before ``credential``, one per challenge.
    var credentialQueue: [CefCredential?] = []
    private(set) var leaveRequests = 0
    private(set) var loadErrors: [CefLoadError] = []
    private(set) var challenges: [CefAuthenticationChallenge] = []
    private(set) var terminations: [CefTerminationReason] = []

    func profile(_ profile: CefProfile, decideDestinationFor download: CefDownload) async -> CefDownloadDecision {
        if followsDownloadPolicy { return .default(for: download) }
        return downloadDestination.map { .save(to: $0.appendingPathComponent(download.suggestedFilename)) } ?? .cancel
    }

    func page(_ page: CefPage, confirmLeavingPage isReload: Bool) async -> Bool {
        leaveRequests += 1
        return leavesPage
    }

    func page(_ page: CefPage, didFailLoad error: CefLoadError) {
        loadErrors.append(error)
    }

    func page(_ page: CefPage, credentialFor challenge: CefAuthenticationChallenge) async -> CefCredential? {
        challenges.append(challenge)
        return credentialQueue.isEmpty ? credential : credentialQueue.removeFirst()
    }

    func page(_ page: CefPage, renderProcessDidTerminate reason: CefTerminationReason) {
        terminations.append(reason)
    }
}

/// Pages for the behavior checks, at `selftest://edge/…`.
struct EdgePages: CefSchemeHandler {
    func response(for request: CefSchemeRequest) async -> CefSchemeResponse {
        let path = request.url?.path ?? ""
        switch path {
        case "/slow.html":
            try? await Task.sleep(for: .seconds(4))
            return Self.page("<title>slow</title>")
        case "/icon.png":
            return CefSchemeResponse(mimeType: "image/png", body: Self.iconPNG)
        case "/tone.wav":
            return CefSchemeResponse(mimeType: "audio/wav", body: Self.toneWAV)
        case "/favicon.html":
            return Self.page("<title>favicon</title><link rel=icon href=icon.png><p>favicon</p>")
        case "/heavy.html":
            // A tall page whose `__allocate()` dirties 200 MB in its renderer.
            return Self.page("""
                <title>heavy</title><link rel=icon href=icon.png><div style="height: 5000px">heavy</div>
                <script>window.__allocate = () => (window.__heavy = new Float64Array(25e6).fill(1.5)).length;</script>
                """)
        case "/leave.html":
            return Self.page("""
                <title>leave</title><p>leave</p>
                <script>addEventListener('beforeunload', e => { e.preventDefault(); e.returnValue = ''; });</script>
                """)
        case "/leave-frame.html":
            return Self.page("<title>leave-frame</title><iframe src=\"leave.html\"></iframe>")
        case "/plain-xframe.html":
            return Self.page("<title>plain-xframe</title><iframe src=\"selftest://edge-frame/tab.html\"></iframe>")
        default:
            let name = path.dropFirst().split(separator: ".").first.map(String.init) ?? "page"
            return Self.page("<title>\(name)</title><p>\(name)</p>")
        }
    }

    /// A solid red 32 × 32 PNG.
    static let iconPNG: Data = {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<32 { for y in 0..<32 { bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: x, y: y) } }
        return bitmap.representation(using: .png, properties: [:])!
    }()

    /// One second of a quiet 440 Hz tone: 16-bit mono PCM at 22.05 kHz.
    static let toneWAV: Data = {
        let rate = 22_050
        var samples = Data(capacity: rate * 2)
        for index in 0..<rate {
            let value = Int16(sin(2 * Double.pi * 440 * Double(index) / Double(rate)) * 3000)
            withUnsafeBytes(of: value.littleEndian) { samples.append(contentsOf: $0) }
        }
        var wav = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + samples.count))
        wav.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        wav.append(contentsOf: Array("data".utf8)); append(UInt32(samples.count))
        wav.append(samples)
        return wav
    }()

    private static func page(_ html: String) -> CefSchemeResponse {
        CefSchemeResponse(mimeType: "text/html", body: Data(html.utf8))
    }
}
