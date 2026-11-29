import CCef
import Foundation

/// Log severity for CEF's logging subsystem and console messages.
public enum CefLogSeverity: Sendable, Equatable {
    case `default`
    case verbose
    case debug
    case info
    case warning
    case error
    case fatal
    case disabled

    var cefValue: cef_log_severity_t {
        switch self {
        case .default: return LOGSEVERITY_DEFAULT
        case .verbose: return LOGSEVERITY_VERBOSE
        case .debug: return LOGSEVERITY_DEBUG
        case .info: return LOGSEVERITY_INFO
        case .warning: return LOGSEVERITY_WARNING
        case .error: return LOGSEVERITY_ERROR
        case .fatal: return LOGSEVERITY_FATAL
        case .disabled: return LOGSEVERITY_DISABLE
        }
    }

    init(cefValue: cef_log_severity_t) {
        switch cefValue {
        case LOGSEVERITY_VERBOSE: self = .verbose
        case LOGSEVERITY_INFO: self = .info
        case LOGSEVERITY_WARNING: self = .warning
        case LOGSEVERITY_ERROR: self = .error
        case LOGSEVERITY_FATAL: self = .fatal
        case LOGSEVERITY_DISABLE: self = .disabled
        default: self = .default
        }
    }
}

extension CefRuntime {
    /// Configuration for ``CefRuntime/initialize(configuration:)``. Maps onto
    /// `cef_settings_t`; every knob has a sensible default so `.default` works
    /// out of the box for a bundled app.
    public struct Configuration: Sendable {
        /// Whether Chromium's macOS sandbox confines the helper processes
        /// (renderers, GPU, network and other services). On by default, in
        /// every preset: helpers load `libcef_sandbox.dylib` and seal
        /// themselves before any Chromium code runs, as `cef bundle` sets them
        /// up. Turn it off only to debug a helper, or for a bundle `cef bundle`
        /// did not make; see `docs/sandbox.md`.
        public var isSandboxEnabled: Bool = true

        /// The directory Chromium keeps everything in (`root_cache_path`,
        /// its user data directory): `Local State` and the other
        /// installation-wide files, the default profile in `Default`, and
        /// each persistent profile in a `Profile-<id>` directory beside it
        /// (``CefProfile/persistent(id:displayName:)``). Defaults to
        /// `~/Library/Application Support/<bundle id>/CefSwift`. One app
        /// instance at a time owns it.
        public var rootCacheDirectory: URL?

        /// ``rootCacheDirectory``, or the default under Application Support.
        public var resolvedRootCacheDirectory: URL {
            rootCacheDirectory ?? MappedCefSettings.defaultRootCacheDirectory()
        }

        /// The language of Chromium's own interface: the app's
        /// (``CefRuntime/Localization/application``, the default), the user's, or a
        /// fixed one. Resolved at start-up to a locale the bundle has strings
        /// for; ``CefRuntime/locale`` is the result.
        public var localization: CefRuntime.Localization = .application

        /// How the page names itself to sites: the `User-Agent` header and
        /// `navigator.userAgent`. Chromium's own by default. See
        /// ``CefRuntime/UserAgent`` for what each choice does to client hints.
        public var userAgent: CefRuntime.UserAgent = .chromium

        /// Log verbosity for CEF's log file.
        public var logSeverity: CefLogSeverity = .default

        /// Log file location. Defaults to `debug.log` in the app's data dir.
        public var logFile: URL?

        /// Enables remote DevTools debugging on the given localhost port.
        public var remoteDebuggingPort: Int?

        /// Whether session cookies persist across runs.
        public var persistsSessionCookies: Bool = false

        /// Whether offscreen rendering is available, which
        /// ``CefPage/Rendering/offscreen(frameRate:)`` pages require. Offscreen
        /// pages always use Alloy style.
        public var isOffscreenRenderingEnabled: Bool = false

        /// Explicit path to `Chromium Embedded Framework.framework`. When `nil`
        /// the framework is resolved from the app bundle's Frameworks directory,
        /// then from the `CEF_FRAMEWORK_PATH` environment variable.
        public var frameworkDirectory: URL?

        /// The helper executable to launch (rarely needed; CEF derives the
        /// helper apps from the bundle layout by default).
        public var helperExecutableURL: URL?

        /// Whether Chromium keeps its encryption key in the keychain. The
        /// default, ``CefRuntime/SafeStoragePolicy/automatic``, uses the keychain only
        /// when the app is signed with a developer identity.
        public var safeStorage: CefRuntime.SafeStoragePolicy = .automatic

        /// Which keychain item holds Chromium's key when ``safeStorage`` uses
        /// the keychain: one of the app's own by default. See
        /// ``CefRuntime/KeychainItem``.
        public var keychainItem: CefRuntime.KeychainItem = .application

        /// Whether Chromium applies enterprise policies (the settings an
        /// administrator manages for Chrome) from a preferences domain. Off by
        /// default. See ``CefRuntime/EnterprisePolicy``.
        public var enterprisePolicy: CefRuntime.EnterprisePolicy = .disabled

        /// Custom URL schemes registered in every CEF process (page, renderer,
        /// GPU, …). Declare schemes here, then serve them with
        /// ``CefRuntime/registerSchemeHandler(scheme:domain:handler:)``.
        public var customSchemes: [CefCustomScheme] = []

        /// The languages pages are offered, most preferred first, e.g.
        /// `["en-US", "fr"]`: the `Accept-Language` header and
        /// `navigator.languages`, for every profile. Empty, the default, uses
        /// the user's preferred languages (`Locale.preferredLanguages`), read at
        /// start-up. Chromium adds each language's base (`fr` after `fr-CA`) to
        /// the header.
        ///
        /// The list applies at every launch and wins over the languages set
        /// in `chrome://settings/languages`. A profile can have a list of its
        /// own: ``CefProfile/acceptLanguages``. Spelling follows the spelling
        /// language of macOS (Keyboard settings, Text Input), as in Chrome on
        /// macOS.
        public var acceptLanguages: [String] = []

        /// Extensions the app installs, besides those users install from
        /// the Chrome Web Store or `chrome://extensions`: from the store by
        /// identifier, downloaded in the background; packed ones the app
        /// ships; unpacked directories. Every profile but incognito ones gets
        /// them, and users can disable or remove them; an extension the user
        /// removed is not installed again (an unpacked one is). Chromium
        /// installs extensions from the store and packages disabled, as
        /// another program's, until accepted; CefChromium's
        /// `CefProfile.extensions` accepts the configured ones once.
        /// See ``Extension``.
        public var extensions: [Extension] = []

        /// Directories of native messaging host manifests that extensions in
        /// Chrome-style profiles may use (`chrome.runtime.connectNative`,
        /// `sendNativeMessage`), besides the hosts Chromium finds itself: those
        /// in `NativeMessagingHosts` in the root cache directory and in
        /// `/Library/Application Support/Chromium/NativeMessagingHosts`.
        /// Searched in order at start-up; the first directory with a host's
        /// name wins it, and a manifest the app put in the root cache
        /// directory's `NativeMessagingHosts` wins over all of them. A host
        /// installed while the app runs is found at its next start.
        ///
        /// Empty by default. The ``chrome`` preset lists
        /// ``chromeNativeMessagingHostDirectories``, so that password managers'
        /// extensions reach the desktop apps that installed hosts for Google
        /// Chrome. A host still answers only the extensions its manifest's
        /// `allowed_origins` names, and may check which app started it.
        public var nativeMessagingHostDirectories: [URL] = []

        /// Which loop runs Chromium's main-thread work. See
        /// ``CefRuntime/MessageLoop``.
        public var messageLoop: CefRuntime.MessageLoop = .chromium

        /// How many helper processes Chromium keeps running, trading memory for
        /// speed and resilience. See ``CefRuntime/ProcessPolicy``.
        public var processPolicy: CefRuntime.ProcessPolicy = .automatic

        /// How many hidden pages keep their last frame in the GPU process,
        /// so that showing them again is instant. See
        /// ``CefRuntime/SavedFrames``.
        public var savedFrames: CefRuntime.SavedFrames = .limited

        /// Chromium features to switch on (`--enable-features`), by name.
        public var enabledFeatures: Set<String> = []

        /// Chromium features to switch off (`--disable-features`), by name.
        public var disabledFeatures: Set<String> = []

        /// Chromium preferences — the settings behind `chrome://settings` — by
        /// dotted name. Each applies to every profile when it is first used, or
        /// to the whole app at start-up for the few Chromium keeps application-wide.
        /// They win over the typed options here and in ``profiles``.
        ///
        /// ```swift
        /// configuration.preferences["credentials_enable_service"] = false   // per profile
        /// configuration.preferences["browser.confirm_to_quit"] = false      // application-wide
        /// ```
        ///
        /// Change them later through ``CefProfile/preferences`` or
        /// ``CefRuntime/preferences``.
        public var preferences: [String: CefJSON] = [:]

        /// Chromium's background services: component updates, protected
        /// media (the Widevine CDM) and system notifications.
        public var services = Services()

        /// DNS over HTTPS.
        public var network = Network()

        /// Hyperlink auditing.
        public var privacy = Privacy()

        /// The settings every profile starts with: third-party cookies,
        /// HTTPS-First, password saving and autofill, translation,
        /// preloading and the proxy. A profile overrides them in its own
        /// ``CefProfile/configuration``.
        ///
        /// ```swift
        /// configuration.profiles.privacy.thirdPartyCookies = .block
        /// ```
        public var profiles = CefProfile.Configuration()

        /// Who asks for the credentials a site or proxy wants: the page
        /// delegate's ``CefPageDelegate/page(_:credentialFor:)`` (by
        /// default a native sheet), or Chromium's own dialog. See
        /// ``CefRuntime/AuthenticationPromptPolicy``.
        public var authenticationPrompt: CefRuntime.AuthenticationPromptPolicy = .delegate

        /// Trims Chrome's toolbar and app menu in Chrome-style windows.
        public var chromeToolbar = ChromeToolbar()

        /// Replacements for Chromium's built-in UI strings — the way to rebrand
        /// settings, About, dialogs and internal pages. See ``productName`` for
        /// the common case.
        public var stringOverrides: [CefRuntime.StringID: String] = [:]

        /// Your product's name, shown wherever Chromium would say "Chromium"
        /// (settings, `chrome://version`, dialogs, the About page).
        public var productName: String? {
            get { stringOverrides[.productName] }
            set {
                stringOverrides[.productName] = newValue
                stringOverrides[.shortProductName] = newValue
            }
        }

        /// Extra Chromium command-line switches for the browser process, e.g.
        /// `["proxy-server": "socks5://localhost:1080", "disable-gpu": nil]`.
        /// The escape hatch for anything Chromium supports that this type
        /// doesn't model.
        public var extraCommandLineSwitches: [String: String?] = [:]

        /// Last-chance hook to edit the browser process command line. Called on
        /// the main thread during initialization.
        public var onBeforeCommandLineProcessing: (@Sendable (CefCommandLine) -> Void)?

        public init() {}

        /// A lean configuration for showing your own web content — an editor, a
        /// preview pane, an app UI. Turns off the parts of Chromium that only a
        /// general-purpose browser needs. Fewer background tasks, fewer network
        /// requests, lower idle cost. Compared with ``init()``:
        ///
        /// - ``processPolicy``: ``CefRuntime/ProcessPolicy/onDemand``; renderer
        ///   processes start only when a page needs one.
        /// - ``Services/protectedMedia``: ``CefRuntime/Configuration/Services/ProtectedMedia/disabled``.
        /// - ``Services/componentUpdates``: ``CefRuntime/Setting/disabled``. Content the
        ///   app chooses needs neither the CDM nor the data files the updater
        ///   keeps current (certificate revocation and Certificate Transparency
        ///   lists, Safe Browsing lists, origin trials), and with the updater
        ///   off none of them, Widevine included, is downloaded. They go
        ///   stale: certificates revoked through CRLSets stay trusted, and
        ///   the Certificate Transparency log list stays the one the CEF
        ///   build shipped, which Chromium stops enforcing once it is old
        ///   enough. An app that shows arbitrary sites should turn it back
        ///   on.
        /// - ``Privacy/hyperlinkAuditing``, and in ``profiles``
        ///   ``CefProfile/Configuration/translation``,
        ///   ``CefProfile/Configuration/Network/preloading``,
        ///   ``CefProfile/Configuration/Credentials/passwordSaving`` and
        ///   ``CefProfile/Configuration/Credentials/autofill``:
        ///   ``CefRuntime/Setting/disabled``.
        /// - Switches (``extraCommandLineSwitches``):
        ///   `disable-background-networking` turns off several subsystems that
        ///   make requests in the background (Chromium made it for network
        ///   measurements; it does not cover every request Chromium makes on
        ///   its own); `disable-sync` and `disable-default-apps`: no Chrome
        ///   Sync, and no default apps installed on first run;
        ///   `disable-domain-reliability`: no network error reports to Google;
        ///   `no-first-run` and `no-default-browser-check`: no first-run or
        ///   default-browser prompts.
        /// - ``disabledFeatures``: `MediaRouter` (Cast discovery on the local
        ///   network), `OptimizationHints` (hints fetched from Google for page
        ///   loads) and `AutofillServerCommunication` (form field predictions
        ///   from Google).
        ///
        /// Everything else is as in ``init()``: ``persistsSessionCookies`` is
        /// off, offscreen rendering is off, and the sandbox is on.
        ///
        /// Set ``Services/protectedMedia`` to ``CefRuntime/Configuration/Services/ProtectedMedia/automatic`` to play
        /// protected media; it turns the component updater back on.
        public static var embedded: CefRuntime.Configuration {
            var configuration = CefRuntime.Configuration()
            configuration.processPolicy = .onDemand
            configuration.services.protectedMedia = .disabled
            configuration.services.componentUpdates = .disabled
            configuration.privacy.hyperlinkAuditing = .disabled
            configuration.profiles.translation = .disabled
            configuration.profiles.network.preloading = .disabled
            configuration.profiles.credentials.passwordSaving = .disabled
            configuration.profiles.credentials.autofill = .disabled
            for name in [
                "disable-background-networking", "disable-sync", "disable-default-apps", "disable-domain-reliability",
                "no-first-run", "no-default-browser-check",
            ] {
                configuration.extraCommandLineSwitches[name] = .some(nil)
            }
            configuration.disabledFeatures = ["MediaRouter", "OptimizationHints", "AutofillServerCommunication"]
            return configuration
        }

        /// Chromium's services as Chrome runs them, with Chrome's session
        /// behavior: what an app that shows arbitrary sites, with Chrome's
        /// internal pages and settings, starts from. Compared with ``init()``:
        ///
        /// - ``persistsSessionCookies``: on, so session cookies survive a
        ///   relaunch as they do when Chrome restores a session.
        /// - Switches (``extraCommandLineSwitches``): `no-first-run` and
        ///   `no-default-browser-check`, so Chromium shows neither its
        ///   first-run nor its default-browser prompt.
        /// - ``nativeMessagingHostDirectories``:
        ///   ``chromeNativeMessagingHostDirectories``, so extensions find the
        ///   native messaging hosts installed for Google Chrome and Chromium.
        ///
        /// Everything else is as in ``init()``, which is as Chromium has it
        /// and as users set it in `chrome://settings`:
        /// ``processPolicy`` ``CefRuntime/ProcessPolicy/automatic`` (a spare
        /// renderer is kept running); component updates, Widevine
        /// (``CefRuntime/Configuration/Services/ProtectedMedia/automatic``) and
        /// translation on; background networking and Chrome's default features
        /// on; preloading, third-party cookies, hyperlink auditing, HTTPS-First,
        /// DNS over HTTPS, the password manager and autofill as Chromium decides;
        /// extensions and internal pages available to Chrome-style pages;
        /// offscreen rendering off; the sandbox on.
        public static var chrome: CefRuntime.Configuration {
            var configuration = CefRuntime.Configuration()
            configuration.persistsSessionCookies = true
            configuration.extraCommandLineSwitches["no-first-run"] = .some(nil)
            configuration.extraCommandLineSwitches["no-default-browser-check"] = .some(nil)
            configuration.nativeMessagingHostDirectories = chromeNativeMessagingHostDirectories
            return configuration
        }
    }
}
