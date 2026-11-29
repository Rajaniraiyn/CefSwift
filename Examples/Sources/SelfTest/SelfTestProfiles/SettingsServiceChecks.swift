import AppKit
import CefChromium
@_spi(Testing) import CefKit
import SelfTestKit

/// CefChromium's settings services: saved zoom levels, search engines,
/// clearing browsing data and the password manager, through the handlers
/// of `chrome://settings` and `chrome.passwordsPrivate`.
extension SelfTest {
    package static func settingsServiceChecks() async {
        let profile = CefProfile.default
        let hosts = ["zoom.settings.cefswift.test", "data.settings.cefswift.test"]
        for host in hosts {
            CefRuntime.shared.registerSchemeHandler(scheme: "https", domain: host, handler: SettingsServicePage())
        }
        defer { hosts.forEach { CefRuntime.shared.removeSchemeHandler(scheme: "https", domain: $0) } }

        func show(_ host: String) async -> (CefPage, CefWindow)? {
            let page = CefPage(url: URL(string: "https://\(host)/")!)
            let window = CefWindow(page: page)
            window.show()
            guard await loaded(page, title: "settings service") else {
                page.close(force: true)
                window.close()
                return nil
            }
            return (page, window)
        }

        // Zoom levels.
        if let (page, window) = await show(hosts[0]) {
            page.zoomLevel = 2
            await expect("settingsServices: zoom levels list the site's") {
                let sites = try await profile.zoomLevels.sites()
                let site = sites.first { $0.host == hosts[0] }
                return (site?.percent == 144 && abs((site?.level ?? 0) - 2) < 0.01, "\(sites)")
            }
            await expect("settingsServices: removing a zoom level resets the site's pages") {
                let left = try await profile.zoomLevels.remove(host: hosts[0])
                let reset = await waitUntil(timeout: .seconds(3)) { page.zoomLevel == 0 }
                return (!left.contains { $0.host == hosts[0] } && reset, "page at \(page.zoomLevel)")
            }
            page.close(force: true)
            window.close()
        }

        await expect("settingsServices: search engines list the default first") {
            let engines = try await profile.searchEngines.engines()
            let isDefault = try await profile.searchEngines.defaultEngine()
            return (engines.count >= 2 && engines.first?.isDefault == true && isDefault?.id == engines.first?.id,
                    "\(engines.map { $0.name + ($0.isDefault ? "*" : "") })")
        }

        // Clearing browsing data with no page of the site open.
        if let (page, window) = await show(hosts[1]) {
            _ = try? await page.evaluateJavaScript("localStorage.setItem('k', 'v'); document.cookie = 'c=1; max-age=3600; secure'; 1")
            page.close(force: true)
            window.close()
            await expect("settingsServices: clearing cookies and site data needs no page") {
                try await profile.browsingData.clear([.cookiesAndSiteData, .cache], in: .lastHour)
                let cookies = try await profile.cookies(for: URL(string: "https://\(hosts[1])/")!)
                guard let (again, againWindow) = await show(hosts[1]) else { return (false, "page did not load") }
                defer { again.close(force: true); againWindow.close() }
                let left = try await again.evaluateJavaScript("[localStorage.getItem('k') ?? '', document.cookie].join('|')")
                return (cookies.isEmpty && left.stringValue == "|", "\(left), \(cookies.count) cookies")
            }
        }

        // Passwords: add, read, remove.
        let passwords = profile.passwords
        await expect("settingsServices: a saved password is listed and removed") {
            let before = try await passwords.list()
            try await passwords.add(url: URL(string: "https://passwords.settings.cefswift.test/login")!, username: "selftest", password: "s3cret")
            guard let saved = try await passwords.list().first(where: { $0.username == "selftest" }) else {
                return (false, "not listed after adding (\(before.count) before)")
            }
            try await passwords.remove(saved)
            let gone = try await !passwords.list().contains { $0.username == "selftest" }
            return (saved.site == "passwords.settings.cefswift.test" && gone, "\(saved.site), removed \(gone)")
        }

        await expect("settingsServices: an incognito profile refuses without opening a host") {
            do {
                _ = try await CefProfile.incognito().searchEngines.engines()
                return (false, "no error")
            } catch { return ("\(error)".contains("incognito"), "\(error)") }
        }
    }
}

/// A page with an origin of its own for the settings-service checks.
struct SettingsServicePage: CefSchemeHandler {
    package func response(for request: CefSchemeRequest) async -> CefSchemeResponse {
        CefSchemeResponse(mimeType: "text/html", body: Data("<!doctype html><title>settings service</title><p>settings".utf8))
    }
}
