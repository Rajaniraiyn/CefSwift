import CefKit
import Foundation

/// A profile's search engines and its default one: what
/// `chrome://settings/searchEngines` shows, and what the address bar
/// searches with.
///
/// ```swift
/// let engines = try await profile.searchEngines.engines()
/// let current = try await profile.searchEngines.defaultEngine()
/// ```
///
/// Calls go to the search-engines handler of `chrome://settings` in a
/// hidden service host: not available in an incognito profile, which uses
/// its original profile's engines.
///
/// Read only. The handler's `setDefaultSearchEngine` works from a page in
/// a window that shows, but from a hidden service host it ended the
/// browser process (a `CHECK`, CEF 158.0.6), so CefChromium does not offer
/// it; users choose in `chrome://settings/searchEngines`.
@MainActor
public struct CefSearchEngines {
    /// A search engine or site search.
    public struct Engine: Sendable, Hashable, Identifiable {
        /// Chromium's identifier for it, such as `db:3`.
        public var id: String
        public var name: String
        /// What to type in the address bar to search with it.
        public var keyword: String
        /// The search address, with `%s` for the terms (and Chromium's own
        /// `{google:…}` placeholders in prepopulated ones).
        public var urlTemplate: String
        public var iconURL: URL?
        public var isDefault: Bool
        public var canBeDefault: Bool
        /// Whether Chromium ships it (Google, Bing, DuckDuckGo…) rather
        /// than the user or a site adding it.
        public var isPrepopulated: Bool
        /// Whether the address bar offers it: inactive site searches are
        /// kept but not offered.
        public var isActive: Bool

        /// Creates a value of your own, for previews and tests.
        public init(
            id: String, name: String, keyword: String, urlTemplate: String, iconURL: URL? = nil,
            isDefault: Bool = false, canBeDefault: Bool = true, isPrepopulated: Bool = false, isActive: Bool = true
        ) {
            self.id = id
            self.name = name
            self.keyword = keyword
            self.urlTemplate = urlTemplate
            self.iconURL = iconURL
            self.isDefault = isDefault
            self.canBeDefault = canBeDefault
            self.isPrepopulated = isPrepopulated
            self.isActive = isActive
        }
    }

    let profile: CefProfile

    /// The search engines and site searches, the default first. Chromium's
    /// own shortcuts (`@bookmarks`, `@history`, `@tabs`) are left out.
    public func engines() async throws -> [Engine] {
        try await call("""
            s => s.send('getCategorizedTemplateUrls').then(r => [
              ...(r.activeSiteShortcuts ?? []).map(e => ({ ...e, active: true })),
              ...(r.inactiveSiteShortcuts ?? []).map(e => ({ ...e, active: false })),
            ])
            """, [:], as: [Record].self, isIdempotent: true)
            .map(\.engine).sorted { $0.isDefault && !$1.isDefault }
    }

    /// The default search engine.
    public func defaultEngine() async throws -> Engine? {
        try await engines().first(where: \.isDefault)
    }

    /// Changes to the engines or the default, made in
    /// `chrome://settings/searchEngines` or by a site adding a site search:
    /// one value per change, the newest kept, while the settings host runs
    /// (a call starts it).
    public var changes: AsyncStream<Void> {
        let events = profile.serviceHosts.events(ChromiumSettingsServices.settings, "search-engines-changed", bufferingPolicy: .bufferingNewest(1))
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { for await _ in events { continuation.yield() }; continuation.finish() }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct Record: Decodable {
        var id: String
        var name: String
        var keyword: String
        var url: String
        var iconURL: String?
        var `default`: Bool
        var canBeDefault: Bool
        var isPrepopulated: Bool
        var active: Bool

        var engine: Engine {
            Engine(id: id, name: name, keyword: keyword, urlTemplate: url, iconURL: iconURL.flatMap(URL.init(string:)),
                   isDefault: `default`, canBeDefault: canBeDefault, isPrepopulated: isPrepopulated, isActive: active)
        }
    }

    private func call<Result: Decodable & Sendable>(
        _ function: String, _ arguments: CefJSON, as type: Result.Type, isIdempotent: Bool
    ) async throws -> Result {
        guard !profile.isIncognito else {
            throw CefError.operationFailed("search engines are not available in an incognito profile")
        }
        return try await profile.serviceHosts.call(
            ChromiumSettingsServices.settings, function, arguments, as: type, isIdempotent: isIdempotent)
    }
}

extension CefProfile {
    /// The profile's search engines and its default one.
    public var searchEngines: CefSearchEngines { CefSearchEngines(profile: self) }
}
