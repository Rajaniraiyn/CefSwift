import CefKit
import Foundation

/// The zoom levels a profile remembers per site: what
/// `chrome://settings/content/zoomLevels` lists.
///
/// ```swift
/// for site in try await profile.zoomLevels.sites() {
///     print(site.host, site.percent)   // "example.com", 125
/// }
/// try await profile.zoomLevels.remove(host: "example.com")
/// ```
///
/// Chromium saves a level for a site when a page on it is zoomed
/// (``CefPage/zoomLevel`` or Chrome's zoom commands) and applies it to every
/// page of the site. There is no call to save a level without a page: set
/// a page's ``CefPage/zoomLevel`` on that site. Removing one returns the
/// site's pages to the default zoom.
///
/// Calls go to the zoom-levels handler of `chrome://settings` in a hidden
/// service host, so they need a profile Chromium can open its settings in:
/// not an incognito one, whose methods throw.
@MainActor
public struct CefZoomLevels {
    /// A site with a zoom level of its own.
    public struct Site: Sendable, Hashable, Identifiable {
        public var id: String { host }
        /// The host, as Chromium keys the level (`example.com`).
        public var host: String
        /// The zoom, as a percentage: 125 for 125%.
        public var percent: Int
        /// The zoom as ``CefPage/zoomLevel`` counts it: 0 for 100%, each
        /// step of 1 scaling by 20%.
        public var level: Double { log(Double(percent) / 100) / log(1.2) }

        /// Creates a value of your own, for previews and tests.
        public init(host: String, percent: Int) {
            self.host = host
            self.percent = percent
        }
    }

    let profile: CefProfile

    /// The sites with a zoom level of their own.
    public func sites() async throws -> [Site] {
        try await call("""
            s => { const next = s.next('onZoomLevelsChanged', 5000); s.post('fetchZoomLevels'); return next.then(a => a[0]); }
            """, [:])
    }

    /// Forgets `host`'s zoom level, so its pages show at the default zoom.
    /// Returns the sites that still have one.
    @discardableResult
    public func remove(host: String) async throws -> [Site] {
        let sites = try await call("""
            (s, a) => { const next = s.next('onZoomLevelsChanged', 5000); s.post('removeZoomLevel', a.host); return next.then(a => a[0]); }
            """, ["host": .string(host)])
        // Chromium reports no zoom changes to pages; read them back.
        CefPage.refreshZoomLevels()
        return sites
    }

    /// Changes to the list: one value per change, the newest kept, while
    /// the settings host runs (a call starts it).
    public var changes: AsyncStream<Void> {
        let events = profile.serviceHosts.events(ChromiumSettingsServices.settings, "onZoomLevelsChanged", bufferingPolicy: .bufferingNewest(1))
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { for await _ in events { continuation.yield() }; continuation.finish() }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct Record: Decodable {
        var hostOrSpec: String
        var zoom: String
    }

    private func call(_ function: String, _ arguments: CefJSON) async throws -> [Site] {
        guard !profile.isIncognito else {
            throw CefError.operationFailed("zoom levels are not available in an incognito profile")
        }
        let records = try await profile.serviceHosts.call(
            ChromiumSettingsServices.settings, function, arguments, as: [Record].self, isIdempotent: arguments == [:])
        return records.compactMap { record in
            // Chromium formats the zoom for display ("125%", "125 %").
            guard let percent = Int(record.zoom.filter(\.isNumber)) else { return nil }
            return Site(host: record.hostOrSpec, percent: percent)
        }
    }
}

extension CefProfile {
    /// The zoom levels the profile remembers per site.
    public var zoomLevels: CefZoomLevels { CefZoomLevels(profile: self) }
}
