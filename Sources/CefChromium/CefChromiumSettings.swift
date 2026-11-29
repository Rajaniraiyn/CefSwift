import CefKit
import Foundation

/// The fonts and languages Chromium offers in its settings, for a
/// browser's own appearance and language screens: what
/// `chrome://settings/fonts` and `chrome://settings/languages` list.
///
/// ```swift
/// let fonts = try await profile.chromiumSettings.fonts()
/// let languages = try await profile.chromiumSettings.languages()
/// try profile.preferences.set("Helvetica", for: .sansSerifFontFamily)
/// try profile.preferences.set(["en-GB", "fr"], for: .acceptLanguages)
/// ```
///
/// The choices themselves are preferences (``CefPreferences``): the font
/// families, the font sizes, ``CefPreferences/Key/acceptLanguages`` and
/// ``CefPreferences/Key/spellingLanguages``.
///
/// Calls go to `chrome://settings` in a hidden service host: not available
/// in an incognito profile.
@MainActor
public struct CefChromiumSettings {
    /// A font family Chromium lets pages and settings use.
    public struct Font: Sendable, Hashable, Identifiable {
        public var id: String { name }
        /// The family name the font preferences take (`Helvetica Neue`).
        public var name: String
        /// The name in the app's language.
        public var displayName: String
        public var isRightToLeft: Bool

        /// Creates a value of your own, for previews and tests.
        public init(name: String, displayName: String, isRightToLeft: Bool = false) {
            self.name = name
            self.displayName = displayName
            self.isRightToLeft = isRightToLeft
        }
    }

    /// A language Chromium knows.
    public struct Language: Sendable, Hashable, Identifiable {
        public var id: String { code }
        /// Its BCP 47 code, as ``CefPreferences/Key/acceptLanguages`` takes
        /// it (`en-GB`).
        public var code: String
        /// Its name in the app's language.
        public var displayName: String
        /// Its name in itself (`Deutsch`).
        public var nativeDisplayName: String
        /// Whether Chromium's own interface can show in it.
        public var supportsUI: Bool
        /// Whether spelling can be checked in it.
        public var supportsSpellcheck: Bool
        /// Whether pages in it can be translated.
        public var supportsTranslate: Bool

        /// Creates a value of your own, for previews and tests.
        public init(
            code: String, displayName: String, nativeDisplayName: String, supportsUI: Bool = false,
            supportsSpellcheck: Bool = false, supportsTranslate: Bool = false
        ) {
            self.code = code
            self.displayName = displayName
            self.nativeDisplayName = nativeDisplayName
            self.supportsUI = supportsUI
            self.supportsSpellcheck = supportsSpellcheck
            self.supportsTranslate = supportsTranslate
        }
    }

    let profile: CefProfile

    /// The font families installed, as Chromium lists them (the font
    /// handler's `fetchFontsData`).
    public func fonts() async throws -> [Font] {
        try await profile.settingsCall(ChromiumSettingsServices.settings, """
            s => s.send('fetchFontsData').then(r => (r.fontList ?? []).map(([name, displayName, direction]) =>
              ({ name, displayName: displayName ?? name, rtl: direction === 'rtl' })))
            """, as: [FontRecord].self, isIdempotent: true, feature: "fonts are")
            .map { Font(name: $0.name, displayName: $0.displayName, isRightToLeft: $0.rtl) }
    }

    /// The languages Chromium knows
    /// (`chrome.languageSettingsPrivate.getLanguageList`).
    public func languages() async throws -> [Language] {
        try await profile.settingsCall(ChromiumSettingsServices.settings, """
            s => chrome.languageSettingsPrivate.getLanguageList().then(list => list.map(l => ({
              code: l.code, displayName: l.displayName, nativeDisplayName: l.nativeDisplayName,
              ui: !!l.supportsUI, spellcheck: !!l.supportsSpellcheck, translate: !!l.supportsTranslate,
            })))
            """, as: [LanguageRecord].self, isIdempotent: true, feature: "languages are")
            .map {
                Language(code: $0.code, displayName: $0.displayName, nativeDisplayName: $0.nativeDisplayName,
                         supportsUI: $0.ui, supportsSpellcheck: $0.spellcheck, supportsTranslate: $0.translate)
            }
    }

    private struct FontRecord: Decodable {
        var name: String
        var displayName: String
        var rtl: Bool
    }

    private struct LanguageRecord: Decodable {
        var code: String
        var displayName: String
        var nativeDisplayName: String
        var ui: Bool
        var spellcheck: Bool
        var translate: Bool
    }
}

extension CefProfile {
    /// The fonts and languages Chromium offers in its settings.
    public var chromiumSettings: CefChromiumSettings { CefChromiumSettings(profile: self) }
}
