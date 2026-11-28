import CefKit
import Foundation

/// Clears a profile's browsing data over a time range, as Chrome's "Delete
/// browsing data" dialog does, with no page open.
///
/// ```swift
/// try await profile.browsingData.clear([.cookiesAndSiteData, .cache], in: .lastHour)
/// ```
///
/// Calls go to the clear-browsing-data handler of `chrome://settings` in a
/// hidden service host: not available in an incognito profile, whose data
/// ends with it.
///
/// History and the download list are not among the kinds: asking the
/// handler for them from a hidden host ended the browser process (a
/// `CHECK`, CEF 158.0.6), though it clears them for a page in a window that
/// shows. Remove history with `profile.history.remove(_:)`.
@MainActor
public struct CefBrowsingData {
    /// Kinds of data to clear.
    public struct Kinds: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        /// The HTTP cache.
        public static let cache = Kinds(rawValue: 1 << 2)
        /// Cookies and every kind of site storage.
        public static let cookiesAndSiteData = Kinds(rawValue: 1 << 3)
        /// Autofill form entries.
        public static let formData = Kinds(rawValue: 1 << 4)
        /// Site settings: permissions and other per-site choices.
        public static let siteSettings = Kinds(rawValue: 1 << 5)
        /// Data of installed web apps.
        public static let hostedAppData = Kinds(rawValue: 1 << 6)

        /// Chromium's deletion preferences, the names its handler takes.
        var preferenceNames: [String] {
            let names: [(Kinds, String)] = [
                (.cache, "browser.clear_data.cache"), (.cookiesAndSiteData, "browser.clear_data.cookies"),
                (.formData, "browser.clear_data.form_data"), (.siteSettings, "browser.clear_data.site_settings"),
                (.hostedAppData, "browser.clear_data.hosted_apps_data"),
            ]
            return names.filter { contains($0.0) }.map(\.1)
        }
    }

    /// How far back to clear.
    public enum TimeRange: Int, Sendable, CaseIterable {
        // Chromium's `browsing_data::TimePeriod`, the ranges its desktop
        // dialog offers. The iOS-only 15-minute range (6) ended the browser
        // process when tried (a CHECK).
        case lastHour = 0
        case lastDay = 1
        case lastWeek = 2
        case lastFourWeeks = 3
        case allTime = 4
    }

    let profile: CefProfile

    /// Clears `kinds` in `range`, and returns once Chromium has.
    public func clear(_ kinds: Kinds, in range: TimeRange) async throws {
        guard !kinds.isEmpty else { return }
        guard !profile.isIncognito else {
            throw CefError.operationFailed("clearing browsing data is not available in an incognito profile")
        }
        _ = try await profile.serviceHosts.call(
            ChromiumSettingsServices.settings,
            "(s, a) => s.send('initializeClearBrowsingData').then(() => s.send('clearBrowsingData', a.prefs, a.period))",
            ["prefs": .array(kinds.preferenceNames.map(CefJSON.string)), "period": .number(Double(range.rawValue))],
            as: CefJSON.self, timeout: .seconds(120))
    }
}

extension CefProfile {
    /// Clears the profile's browsing data over a time range.
    public var browsingData: CefBrowsingData { CefBrowsingData(profile: self) }
}
