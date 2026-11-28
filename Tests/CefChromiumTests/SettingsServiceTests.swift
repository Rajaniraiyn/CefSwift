import Foundation
import Testing

@testable import CefChromium
@testable import CefKit

/// What the settings services send Chromium, and what they refuse without
/// asking it. Chromium's handlers `CHECK` unknown values, so these names
/// must match Chromium 158's exactly.
@MainActor
struct SettingsServiceTests {
    @Test func browsingDataKindsUseChromiumsDeletionPreferences() {
        #expect(CefBrowsingData.Kinds([.cache, .cookiesAndSiteData]).preferenceNames == [
            "browser.clear_data.cache", "browser.clear_data.cookies",
        ])
        #expect(CefBrowsingData.Kinds([.formData, .siteSettings, .hostedAppData]).preferenceNames == [
            "browser.clear_data.form_data", "browser.clear_data.site_settings", "browser.clear_data.hosted_apps_data",
        ])
    }

    @Test func timeRangesAreChromiumsTimePeriods() {
        // browsing_data::TimePeriod.
        #expect(CefBrowsingData.TimeRange.lastHour.rawValue == 0)
        #expect(CefBrowsingData.TimeRange.allTime.rawValue == 4)
        #expect(CefBrowsingData.TimeRange.allCases.map(\.rawValue) == [0, 1, 2, 3, 4])
    }

    @Test func zoomPercentagesBecomeLevels() {
        #expect(abs(CefZoomLevels.Site(host: "a", percent: 144).level - 2) < 0.01)
        #expect(CefZoomLevels.Site(host: "a", percent: 100).level == 0)
        #expect(CefZoomLevels.Site(host: "a", percent: 50).level < 0)
    }

    @Test func incognitoProfilesRefuse() async {
        let incognito = CefProfile.incognito()
        await #expect(throws: CefError.self) { _ = try await incognito.zoomLevels.sites() }
        await #expect(throws: CefError.self) { _ = try await incognito.searchEngines.engines() }
        await #expect(throws: CefError.self) { try await incognito.browsingData.clear(.cache, in: .lastHour) }
        await #expect(throws: CefError.self) { _ = try await incognito.passwords.list() }
    }

    @Test func clearingNothingAsksNothing() async throws {
        try await CefProfile.incognito().browsingData.clear([], in: .allTime)
    }
}
