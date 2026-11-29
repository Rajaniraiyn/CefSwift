import AppKit
import CefChromium
@_spi(Testing) import CefKit
import SelfTestKit

/// CefChromium's settings services beyond `settingsServices`: capture
/// devices, protocol handlers, autofill, fonts and languages, and tab
/// lifecycles, with the typed preferences they go with.
/// `SELFTEST_TIMINGS=1` prints warm-call latencies.
extension SelfTest {
    package static func chromiumSettingsChecks() async {
        let profile = CefProfile.default
        let host = "handlers.cefswift.test"
        CefRuntime.shared.registerSchemeHandler(scheme: "https", domain: host, handler: ProtocolHandlerPage())
        defer { CefRuntime.shared.removeSchemeHandler(scheme: "https", domain: host) }

        for kind in CefCaptureDevices.Kind.allCases {
            await expect("chromiumSettings: \(kind) devices list with the preferred one") {
                let list = try await profile.captureDevices.list(kind)
                let consistent = (list.preferred == nil) == list.devices.isEmpty
                guard consistent, let original = list.preferred, let other = list.devices.last else {
                    return (consistent, "\(list)")
                }
                try await profile.captureDevices.setPreferred(other, for: kind)
                let changed = try await profile.captureDevices.list(kind).preferred
                try await profile.captureDevices.setPreferred(original, for: kind)
                let restored = try await profile.captureDevices.list(kind).preferred
                return (changed == other && restored == original,
                        "\(list.devices.map(\.name)); set \(changed?.name ?? "none"), restored \(restored?.name ?? "none")")
            }
        }

        await expect("chromiumSettings: fonts and languages list Chromium's") {
            let fonts = try await profile.chromiumSettings.fonts()
            let languages = try await profile.chromiumSettings.languages()
            let english = languages.first { $0.code == "en-US" }
            return (fonts.contains { $0.name == "Helvetica" } && english?.supportsUI == true,
                    "\(fonts.count) fonts, \(languages.count) languages, en-US \(String(describing: english))")
        }

        await expect("chromiumSettings: font and startup preferences are typed") {
            let preferences = profile.preferences
            let before = preferences[.sansSerifFontFamily]
            try preferences.set("Helvetica Neue", for: .sansSerifFontFamily)
            let set = preferences[.sansSerifFontFamily]
            try preferences.reset(.sansSerifFontFamily)
            let startup = preferences[.startupBehavior]
            let urls = preferences[.startupURLs]
            return (set == "Helvetica Neue" && preferences[.sansSerifFontFamily] == before && startup != nil && urls != nil,
                    "\(before ?? "nil") → \(set ?? "nil"); startup \(String(describing: startup)), \(String(describing: urls))")
        }

        await protocolHandlerChecks(profile: profile, host: host)
        await autofillChecks(profile: profile)

        let page = CefPage(url: URL(string: "https://\(host)/")!)
        let window = CefWindow(page: page)
        window.show()
        if await loaded(page, title: "handlers") {
            await expect("chromiumSettings: tab lifecycles list a Chrome-style page") {
                let tabs = try await CefTabLifecycle.tabs()
                let tab = tabs.first { $0.url?.host() == host }
                return (tab?.state == .active && tab?.visibility == .visible, "\(tabs.map { "\($0.title) \($0.state)" })")
            }
        }
        if ProcessInfo.processInfo.environment["SELFTEST_TIMINGS"] != nil {
            await printSettingsTimings(profile: profile)
        }
        page.close(force: true)
        window.close()

        await expect("chromiumSettings: an incognito profile refuses") {
            do {
                _ = try await CefProfile.incognito().autofill.addresses()
                return (false, "no error")
            } catch { return ("\(error)".contains("incognito"), "\(error)") }
        }
    }

    private static func protocolHandlerChecks(profile: CefProfile, host: String) async {
        final class Allow: CefPageDelegate {
            var requests: [CefPermissionRequest.Kinds] = []
            func page(_ page: CefPage, decidePermissionFor request: CefPermissionRequest) async -> CefPermissionDecision {
                requests.append(request.kinds)
                return .allow
            }
        }
        let delegate = Allow()
        let page = CefPage(url: URL(string: "https://\(host)/")!)
        page.delegate = delegate
        let window = CefWindow(page: page)
        window.show()
        defer {
            page.close(force: true)
            window.close()
        }
        guard await loaded(page, title: "handlers") else {
            check("chromiumSettings: handler page loads", false, detail: page.title)
            return
        }
        // Registering needs a user gesture: a click on the page.
        _ = try? await page.evaluateJavaScript(
            "addEventListener('mousedown', () => { window.__r = 'down'; try { navigator.registerProtocolHandler('web+cefswift', '/open?u=%s'); window.__r = 'ok'; } catch (e) { window.__r = String(e); } }); 0")
        page.hostViewDidBecomeKey()
        _ = try? await page.evaluateJavaScript("new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(0))))")
        page.click(at: CGPoint(x: 20, y: 20))
        await expect("chromiumSettings: a registered protocol handler is listed, made default and removed") {
            var state = try await profile.protocolHandlers.list()
            _ = await waitUntilAsync(timeout: .seconds(5)) {
                state = (try? await profile.protocolHandlers.list()) ?? state
                return state.handlers.contains { $0.scheme == "web+cefswift" }
            }
            guard let handler = state.handlers.first(where: { $0.scheme == "web+cefswift" }) else {
                return (false, "not listed: \(state); permission requests \(delegate.requests), page \((try? await page.evaluateJavaScript("window.__r ?? 'none'")) ?? .null)")
            }
            let made = try await profile.protocolHandlers.setDefault(handler)
            let left = try await profile.protocolHandlers.remove(handler)
            return (handler.host == host && handler.urlTemplate.hasSuffix("/open?u=%s")
                        && made.handlers.contains { $0.scheme == "web+cefswift" && $0.isDefault }
                        && !left.handlers.contains { $0.scheme == "web+cefswift" },
                    "\(handler); after remove \(left.handlers)")
        }
    }

    private static func autofillChecks(profile: CefProfile) async {
        let preferences = profile.preferences
        let filled = (preferences[.fillsAddresses], preferences[.fillsPaymentCards])
        try? preferences.set(true, for: .fillsAddresses)
        try? preferences.set(true, for: .fillsPaymentCards)
        defer {
            try? preferences.set(filled.0, for: .fillsAddresses)
            try? preferences.set(filled.1, for: .fillsPaymentCards)
        }
        let autofill = profile.autofill
        await expect("chromiumSettings: an address is saved, listed and removed") {
            for left in try await autofill.addresses() where left[.email] == "ada@example.com" { try await autofill.remove(left) }
            try await autofill.save(CefAutofill.Address(fields: [.fullName: "Ada Lovelace", .email: "ada@example.com", .city: "London", .country: "GB"]))
            guard let saved = try await autofill.addresses().first(where: { $0[.email] == "ada@example.com" }) else {
                return (false, "not listed: \(try await autofill.addresses())")
            }
            try await autofill.remove(saved)
            let gone = try await !autofill.addresses().contains { $0.id == saved.id }
            return (saved[.city] == "London" && saved.label == "Ada Lovelace" && gone, "\(saved.fields), removed \(gone)")
        }

        // Cards are read only: one is added and removed through
        // chrome://settings itself.
        let settings = CefPage(url: URL(string: "chrome://settings/strings.m.js")!)
        let window = CefWindow(page: settings)
        window.show()
        defer {
            settings.close(force: true)
            window.close()
        }
        guard await loaded(settings) else { return }
        await expect("chromiumSettings: a payment card is listed without its number") {
            _ = try await settings.evaluateJavaScript("""
                Promise.resolve(chrome.autofillPrivate.saveCreditCard({ name: 'Ada Lovelace', cardNumber: '4111111111111111',
                  expirationMonth: '12', expirationYear: '2031' })).then(() => new Promise(r => setTimeout(r, 300))).then(() => 0)
                """)
            let cards = try await autofill.paymentCards()
            guard let card = cards.first(where: { $0.cardholderName == "Ada Lovelace" }) else { return (false, "\(cards)") }
            _ = try await settings.evaluateJavaScript(
                "Promise.resolve(chrome.autofillPrivate.removePaymentsEntity('\(card.id)')).then(() => 0)")
            return (card.label.contains("1111") && !card.label.contains("4111") && card.expirationYear == 2031,
                    "\(card)")
        }
    }

    private static func printSettingsTimings(profile: CefProfile) async {
        func time(_ name: String, _ body: () async throws -> Void) async {
            var samples: [Duration] = []
            for _ in 0..<20 {
                let start = ContinuousClock.now
                do { try await body() } catch { print("TIMING \(name) failed: \(error)"); return }
                samples.append(ContinuousClock.now - start)
            }
            samples.sort()
            func ms(_ d: Duration) -> String { String(format: "%.2f", Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000) }
            print("TIMING \(name): p50 \(ms(samples[10])) ms, p95 \(ms(samples[18])) ms")
        }
        await time("captureDevices.list(.camera)") { _ = try await profile.captureDevices.list(.camera) }
        await time("captureDevices.list(.microphone)") { _ = try await profile.captureDevices.list(.microphone) }
        await time("protocolHandlers.list()") { _ = try await profile.protocolHandlers.list() }
        await time("autofill.addresses()") { _ = try await profile.autofill.addresses() }
        await time("autofill.paymentCards()") { _ = try await profile.autofill.paymentCards() }
        await time("chromiumSettings.fonts()") { _ = try await profile.chromiumSettings.fonts() }
        await time("chromiumSettings.languages()") { _ = try await profile.chromiumSettings.languages() }
        await time("CefTabLifecycle.tabs()") { _ = try await CefTabLifecycle.tabs() }
    }
}

/// A page that registers a protocol handler.
struct ProtocolHandlerPage: CefSchemeHandler {
    package func response(for request: CefSchemeRequest) async -> CefSchemeResponse {
        CefSchemeResponse(mimeType: "text/html", body: Data("<!doctype html><title>handlers</title><p>handlers".utf8))
    }
}
