# Guide

Task-oriented reference for CefSwift, a library that embeds CEF in any
macOS app and exposes CEF's and Chromium's capabilities to Swift. The core,
`CefKit`, covers the runtime, pages, profiles, views and windows;
`CefSwiftUI` adds SwiftUI; `CefPasskeys` and `CefChromium` are optional
libraries. What a browser product decides (its UI, defaults, when to use a
capability) is the app's: the Browser example in `Examples/` shows one
built this way.

Snippets assume `import CefSwiftUI`, which re-exports `CefKit`; an AppKit
app imports `CefKit` alone (see [In AppKit](#in-appkit)), and passkey and
Chromium-store snippets also `import CefPasskeys` or `import CefChromium`.
The runtime, page, window and profile APIs are `@MainActor`.

- [Starting Chromium](#starting-chromium)
  - [Configuration](#configuration)
  - [Languages](#languages)
  - [Services and privacy](#services-and-privacy)
  - [System notifications](#system-notifications)
  - [Prompts macOS shows](#prompts-macos-shows)
  - [Keychain access](#keychain-access)
  - [Enterprise policies](#enterprise-policies)
  - [Signing and capabilities](#signing-and-capabilities)
  - [Preferences](#preferences)
  - [Relaunching](#relaunching)
- [Pages](#pages)
  - [Waiting for a load](#waiting-for-a-load)
  - [PDF](#pdf)
  - [Attachments](#attachments)
- [Showing a page](#showing-a-page)
  - [Background](#background)
  - [In AppKit](#in-appkit)
  - [Offscreen rendering](#offscreen-rendering)
  - [Animating a page](#animating-a-page)
  - [Title bars in web content](#title-bars-in-web-content)
  - [Tooltips](#tooltips)
  - [Swipe navigation](#swipe-navigation)
  - [Offscreen accessibility](#offscreen-accessibility)
  - [Keyboard focus](#keyboard-focus)
- [Discarding pages](#discarding-pages)
- [Lifecycle and energy](#lifecycle-and-energy)
- [Processes](#processes)
  - [Unresponsive pages](#unresponsive-pages)
- [JavaScript](#javascript)
  - [Frames](#frames)
  - [User scripts and style sheets](#user-scripts-and-style-sheets)
  - [Bridge](#bridge)
- [Decisions](#decisions)
  - [Permissions](#permissions)
  - [Built-in sheets](#built-in-sheets)
  - [HTTP authentication](#http-authentication)
  - [Navigation and new windows](#navigation-and-new-windows)
  - [Back and forward](#back-and-forward)
  - [Links to other apps](#links-to-other-apps)
  - [Downloads](#downloads)
  - [File choosers](#file-choosers)
  - [Passkeys](#passkeys)
- [Context menu](#context-menu)
- [Chrome-style windows](#chrome-style-windows)
  - [Connection security](#connection-security)
  - [Client certificates](#client-certificates)
  - [Toolbar and window](#toolbar-and-window)
  - [Tabs](#tabs)
  - [Popups](#popups)
  - [Chrome commands](#chrome-commands)
  - [Chromium's own interface](#chromiums-own-interface)
  - [Tabs Chromium opens itself](#tabs-chromium-opens-itself)
- [Customizing Chromium's own pages](#customizing-chromiums-own-pages)
- [Profiles](#profiles)
  - [What is configured where](#what-is-configured-where)
  - [Request filter](#request-filter)
  - [Profile settings](#profile-settings)
  - [Loading a persistent profile](#loading-a-persistent-profile)
  - [Network maintenance](#network-maintenance)
  - [Requests through Chromium's network stack](#requests-through-chromiums-network-stack)
  - [Site settings](#site-settings)
  - [Bookmarks, history and suggestions](#bookmarks-history-and-suggestions)
  - [Zoom levels, search engines, browsing data and passwords](#zoom-levels-search-engines-browsing-data-and-passwords)
  - [Chromium's tabs: windows, tabs and groups](#chromiums-tabs-windows-tabs-and-groups)
  - [Restoring tabs and sessions](#restoring-tabs-and-sessions)
- [Extensions](#extensions)
  - [The profile's extensions](#the-profiles-extensions)
  - [Installing extensions with the app](#installing-extensions-with-the-app)
  - [Toolbars, popups and the Web Store](#toolbars-popups-and-the-web-store)
  - [Native messaging hosts](#native-messaging-hosts)
  - [Trust](#trust)
- [DevTools](#devtools)
- [Compatibility with bot protection](#compatibility-with-bot-protection)
  - [What a page sees of CefSwift](#what-a-page-sees-of-cefswift)
  - [Features that use the DevTools Protocol](#features-that-use-the-devtools-protocol)
  - [How the app names itself](#how-the-app-names-itself)
  - [Offscreen pages](#offscreen-pages)
  - [Google sign-in](#google-sign-in)
  - [Differences that stay](#differences-that-stay)
- [Serving your own content](#serving-your-own-content)
  - [Where a handler runs](#where-a-handler-runs)
  - [Large and streamed bodies](#large-and-streamed-bodies)
- [Playing streaming services](#playing-streaming-services)
  - [Widevine in Chromium](#widevine-in-chromium)
  - [WebKit and FairPlay](#webkit-and-fairplay)
  - [Services](#services)
  - [System media decoders](#system-media-decoders)
  - [FairPlay in Chromium pages](#fairplay-in-chromium-pages)
- [Shipping updates with Sparkle](#shipping-updates-with-sparkle)
- [Footprint and launch time](#footprint-and-launch-time)
  - [What every bundle does](#what-every-bundle-does)
  - [What the presets turn off](#what-the-presets-turn-off)
  - [Process policy](#process-policy)
  - [Tuning a browser](#tuning-a-browser)
- [Known limits](#known-limits)

## Starting Chromium

A SwiftUI app conforms to `CefSwiftApp` instead of `App`. Before SwiftUI
starts, it installs the `NSApplication` subclass Chromium needs
(`CefApplication`) and calls `CefRuntime.shared.initialize(configuration:)`
with `runtimeConfiguration`:

```swift
@main
struct MyApp: CefSwiftApp {
    static var runtimeConfiguration: CefRuntime.Configuration {
        var configuration = CefRuntime.Configuration.embedded
        configuration.isOffscreenRenderingEnabled = true
        return configuration
    }

    init() {
        // Chromium is running here; register scheme handlers before any page loads.
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
```

If Chromium cannot start, `CefSwiftApp` prints the reason and exits with
status 1. If another instance of the app already uses the same data
directory, Chromium hands the launch to it and this process exits with
status 0; see [Relaunching](#relaunching).

An AppKit app initializes the runtime first thing in `main`, before anything
touches `NSApp` and before it starts work on other threads (loading the
framework makes Chromium's allocator the default malloc zone, and a thread
freeing memory while the zones are swapped can crash the app):

```swift
@main
@MainActor
enum Main {
    static func main() {
        do {
            try CefRuntime.shared.initialize(configuration: .embedded)
        } catch .anotherInstanceRunning {
            exit(0)
        } catch {
            fatalError("\(error)")
        }
        let delegate = AppDelegate()
        NSApp.delegate = delegate
        withExtendedLifetime(delegate) { NSApp.run() }
    }
}
```

Quitting through `NSApp.terminate(_:)` closes every page first, so pages
can run `beforeunload` handlers, and then shuts Chromium down; there is no
shutdown call of your own to make. `CefRuntime.shared.state` goes from
`.notStarted` through `.starting` to `.running`, and at quit through
`.stopping` to `.stopped`. Chromium starts once per process: `initialize`
throws `CefError.alreadyInitialized` while it runs and `CefError.shutDown`
after it has stopped.

### Configuration

Start from a preset and change what you need:

| Preset | Use |
|---|---|
| `CefRuntime.Configuration.embedded` | Showing your own or trusted web content. Turns off background networking, component updates, Widevine, sync, translation, preloading, hyperlink auditing, password saving and autofill, first-run and default-browser prompts, and starts renderer processes only when a page needs one. With component updates off, CRLSets and the Certificate Transparency log list go stale, so an app that shows arbitrary sites should turn `services.componentUpdates` back on. |
| `CefRuntime.Configuration.chrome` | Arbitrary sites with Chrome's services. Keeps session cookies across launches and skips first-run and default-browser prompts; everything else is as Chromium has it and as users set it in `chrome://settings`, Widevine included. |
| `CefRuntime.Configuration()` | Chromium's defaults. |

Common options:

| Property | Effect |
|---|---|
| `isOffscreenRenderingEnabled` | Required for `.offscreen` pages. Off by default. |
| `customSchemes` | URL schemes of your own, registered in every Chromium process. See [Serving your own content](#serving-your-own-content). |
| `preferences` | Chromium preferences by dotted name. See [Preferences](#preferences). |
| `productName`, `stringOverrides` | Your product name, and replacements for other built-in strings. See [Customizing Chromium's own pages](#customizing-chromiums-own-pages). |
| `chromeToolbar` | Hides Chrome app-menu commands, toolbar buttons and page-action icons in Chrome-style windows. |
| `extensions` | Extensions the app installs: `.webStore(id)`, `.package(at:id:version:)`, `.unpacked(at:)`. See [Extensions](#extensions). |
| `nativeMessagingHostDirectories` | Directories of native messaging hosts extensions may use, besides Chromium's own; `.chrome` lists Google Chrome's and Chromium's. See [Native messaging hosts](#native-messaging-hosts). |
| `processPolicy` | How many helper processes Chromium keeps running. See [Footprint and launch time](#footprint-and-launch-time). |
| `enabledFeatures`, `disabledFeatures` | Chromium feature names, passed as `--enable-features` and `--disable-features`. `CADisplayLinkInGpu` in `enabledFeatures` makes frames follow the display's refresh exactly, as in Chrome, but windowed pages then show white bars while an animation grows them ([measured](design-notes.md#closing-the-gaps-to-chrome)). |
| `safeStorage`, `keychainItem` | Whether Chromium uses the keychain, and which item. See [Keychain access](#keychain-access). |
| `services`, `network`, `privacy`, `security`, `credentials` | Component updates, protected media, translation and system notifications; preloading and DNS over HTTPS; third-party cookies and hyperlink auditing; HTTPS-First; password saving and autofill. See [Services and privacy](#services-and-privacy). |
| `enterprisePolicy` | Whether Chromium applies administrator-managed policies, and from which preferences domain. See [Enterprise policies](#enterprise-policies). |
| `authenticationPrompt` | Who asks for HTTP sign-in credentials. See [HTTP authentication](#http-authentication). |
| `services.protectedMedia` | Whether Chromium fetches Google's Widevine CDM for protected (DRM) media: `.automatic`, `.disabled` (the `.embedded` preset), or `.preinstalled(widevineDirectory:)`. See [Playing streaming services](#playing-streaming-services). |
| `services.systemMediaDecoders` | **Experimental**, empty by default: `.audio` plays AAC, AC-3, E-AC-3 and Apple Lossless with macOS's decoders, `.video` H.264 and HEVC (re-encoded as VP9), in a sandboxed XPC service the `systemMediaDecoders` capability adds. See [System media decoders](#system-media-decoders). |
| `rootCacheDirectory` | Where Chromium keeps its data: `Local State`, the default profile in `Default`, each persistent profile in `Profile-<id>` beside it. Defaults to `~/Library/Application Support/<bundle ID>/CefSwift`. See [Profiles](#profiles). |
| `persistsSessionCookies` | Whether session cookies survive a relaunch. |
| `localization`, `acceptLanguages` | The language of Chromium's own interface, and the languages pages are offered. See [Languages](#languages). |
| `userAgent` | How the page names itself to sites: Chromium's own, with your product's token, or a string of your own. See [Compatibility with bot protection](#compatibility-with-bot-protection). |
| `logSeverity`, `logFile` | Chromium's log. |
| `remoteDebuggingPort` | Exposes the DevTools Protocol on a localhost port. Leave it `nil` in shipping apps. |
| `isSandboxEnabled` | Chromium's macOS sandbox for the helper processes. On by default; see [Sandbox](sandbox.md). |
| `extraCommandLineSwitches`, `onBeforeCommandLineProcessing` | Any other Chromium switch, such as `["proxy-server": "socks5://localhost:1080"]`. |
| `frameworkDirectory`, `helperExecutableURL` | Override where the framework and helper are found. Rarely needed. |

### Languages

`configuration.localization` chooses the language of Chromium's own
interface: menus, dialogs, error pages, `chrome://` pages and the strings
Chromium gives pages, such as a date picker's.

| Policy | Language |
|---|---|
| `.application` (default) | The app's: the localization macOS picks for the app from those it has (`Bundle.main.preferredLocalizations`), which follows the user's language order and the per-app language in System Settings. An English-only app shows Chromium in English. |
| `.system` | The first of the user's preferred languages (`Locale.preferredLanguages`) that Chromium has strings for. |
| `.fixed("de")` | That language. |

CefKit resolves the policy before Chromium starts, against the locale packs
the bundle contains (`cef bundle` keeps those of the app's localizations; see
[Bundling](bundling.md#locale-packs)): the first choice with a pack, else
the app's development language, else English (`en-US`).
`CefRuntime.shared.locale` is the result, such as `"fr"`, `"pt-BR"` or
`"en-US"`. Identifiers map onto Chromium's locales as Chromium matches
them: `zh-Hans` is `zh-CN` and `zh-Hant` is `zh-TW`; `pt` is `pt-BR`;
Spanish for Latin America and the US is `es-419`; English outside the US is
`en-GB`; `iw`, `tl`, `in` and `no` are `he`, `fil`, `id` and `nb`. Chromium
reads the locale once; a change applies at the next launch.

Telling Chromium a locale itself (`extraCommandLineSwitches["lang"]`)
bypasses that check. For a locale without a pack, Chromium starts with a
locale name its strings do not match: it reports the requested locale and
shows English text.

`acceptLanguages` lists the languages pages are offered, the
`Accept-Language` header and `navigator.languages`, most preferred first.
Empty, the default, takes the user's preferred languages at start-up,
whatever the interface language: a French user of an English-only app gets
English menus and French pages. Chromium adds each language's base
(`fr-CA` brings `fr`) to the header. The list applies at every launch and
wins over the languages a user picks in `chrome://settings/languages`. A
profile can have a list of its own; set it before the profile's first
page:

```swift
let profile = CefProfile.persistent(id: "client")
profile.acceptLanguages = ["de-CH", "fr"]
```

Spelling follows the spelling language of macOS (Keyboard settings, Text
Input), as in Chrome on macOS; `spellcheck.dictionaries` reports it and
`browser.enable_spellchecking` turns checking off.

### Services and privacy

Typed options for what Chromium does on its own. Each defaults to
Chromium's behavior, which users can change in `chrome://settings` where
Chromium offers the setting; any other value is set again at every launch
(for a profile's, as Chromium loads the profile) and wins over what users
chose there. A key in `preferences` wins over the typed option that sets
the same preference.

What the whole app shares is in the runtime configuration; what each
profile can choose for itself is in `profiles`, a
`CefProfile.Configuration` every profile starts from, and which a profile
overrides in its own `configuration` ([Profile settings](#profile-settings)):

| Option | Values | Chromium setting | Scope |
|---|---|---|---|
| `services.componentUpdates` | `.automatic`, `.disabled` | `--disable-component-update` | App, at start-up |
| `network.secureDNS` | `.automatic`, `.disabled`, `.secure(templates:)` | `dns_over_https.mode`, `dns_over_https.templates` | App |
| `privacy.hyperlinkAuditing` | `.automatic`, `.disabled` | `--no-pings` | App, at start-up |
| `profiles.translation` | `.automatic`, `.disabled` | `translate.enabled` | Profile |
| `profiles.network.preloading` | `.automatic`, `.standard`, `.extended`, `.disabled` | `net.network_prediction_options` | Profile |
| `profiles.network.proxy` | `.automatic`, `.system`, `.direct`, `.servers(_:bypassing:)`, `.autoConfiguration(_:)` | `proxy` | Profile |
| `profiles.privacy.thirdPartyCookies` | `.automatic`, `.block` | `profile.cookie_controls_mode` | Profile |
| `profiles.security.httpsFirst` | `.automatic`, `.balanced`, `.strict` | `https_first_balanced_mode_enabled`, `https_only_mode_enabled` | Profile |
| `profiles.credentials.passwordSaving` | `.automatic`, `.disabled` | `credentials_enable_service`, `credentials_enable_autosignin` | Profile |
| `profiles.credentials.autofill` | `.automatic`, `.disabled` | `autofill.profile_enabled`, `autofill.credit_card_enabled` | Profile |

```swift
var configuration = CefRuntime.Configuration.chrome
configuration.profiles.privacy.thirdPartyCookies = .block
configuration.profiles.security.httpsFirst = .balanced
configuration.network.secureDNS = .secure(templates: ["https://dns.example/dns-query{?dns}"])
```

- Component updates keep data files current: certificate revocation
  (CRLSet) and Certificate Transparency lists, Safe Browsing file-type and
  SSL error lists, origin trials, subresource filter rules, and the
  Widevine CDM. Turned off, Chromium registers none of them; it still
  fetches one component of its own, the on-device model manifest, which
  no switch stops ([design notes](design-notes.md#locale-packs-swiftshader-and-component-updates)). Protected
  media that needs Widevine keeps the updater on, since the CDM arrives
  through it; see [Widevine in Chromium](#widevine-in-chromium).
- Preloading covers DNS prefetch, preconnect, prefetch and prerender.
  `.disabled` saves those requests; navigations can take longer.
- `.secure(templates:)` sends every lookup to those DNS-over-HTTPS servers,
  which can bypass a network's split DNS or VPN resolver.
- Blocking third-party cookies can break sign-in, payment and comment
  widgets embedded from another site.
- `.strict` HTTPS-First warns before every HTTP page, intranet and device
  pages included; `.balanced` warns only for sites that usually have HTTPS.
- `passwordSaving = .disabled` stops Chromium from offering to save
  passwords and from signing in automatically; it still fills passwords the
  profile saved earlier.
- Hyperlink auditing is the request an `<a ping>` link sends when it is
  followed. Pages can still send requests of their own.

Chromium 156 keeps the Privacy Sandbox ad APIs (Topics, Protected Audience,
ad measurement) off: their preferences default to off and are cleared at
start-up, and no setting turns them on, so there is no option for them.

### System notifications

`services.systemNotifications` decides where pages' notifications appear.
It is the one service option that does not default to Chromium's choice:

| Value | Notifications | Asks macOS |
|---|---|---|
| `.disabled` (default, every preset) | In popups Chromium draws in the app. | Never. Neither the app nor `<App> Helper (Alerts)` touches the notification center, and the Alerts helper does not start. |
| `.automatic` | In macOS's Notification Center, as banners of the app and alerts of its Alerts helper. | At every launch, as Chromium sets up each profile, whether or not a page notifies: macOS shows two permission banners at the first launch, one for the app and one for the Alerts helper. |

A page still has to ask for the notifications permission, and you or the
user have to grant it (`CefPageDelegate`'s permission decision, or
`profile.siteSettings.set(.allow, for: .notifications, origin:)`), in either
case. Turn system notifications on only in an app whose users expect
notifications in Notification Center, and expect the permission banners at
its first launch:

```swift
var configuration = CefRuntime.Configuration.chrome
configuration.services.systemNotifications = .automatic
```

`.disabled` disables Chromium's `SystemNotifications` feature; an app that
lists it in `enabledFeatures` turns system notifications on as well.

### Prompts macOS shows

Nothing CefSwift starts asks macOS for a permission unless your app or a
page asks for the capability first. What each could ask for, and when:

| Prompt | When it can appear | Guard |
|---|---|---|
| Notifications (app and Alerts helper) | At launch, only with `services.systemNotifications = .automatic`. | Off by default. |
| Keychain ("… Safe Storage") | At launch, when Chromium reads its encryption key, with `safeStorage` resolving to `.keychain` (team-signed builds). | Ad hoc and unsigned builds use the mock keychain; see [Keychain access](#keychain-access). |
| Location | When a page calls the Geolocation API and the permission is granted. Chromium registers a location client at launch, which asks nothing. | The page's permission request and your decision. |
| Camera, microphone | When a page calls `getUserMedia` and the permission is granted. Chromium only reads the current authorization at launch, which never prompts. | The same. |
| Local Network | When Cast discovery starts (the Cast dialog, a page's Presentation API) in a configuration with `MediaRouter` on, such as `.chrome`. Chromium browses no service at launch. | `.embedded` disables `MediaRouter`. |
| Bluetooth | When a page calls Web Bluetooth. | The page's request and your decision. |
| Input Monitoring | Never: Chromium only checks the current authorization (`CGPreflightListenEventAccess`) in `.chrome`. | — |
| Passkeys (Touch ID, iCloud Keychain) | When a page asks for a passkey. | The page's request; see [Passkeys](#passkeys). |

SelfTest's `systemPrompts` group checks the notification and TCC rows for
both presets at every run, from inside the app and from the unified log.

### Keychain access

Chromium encrypts cookies and saved passwords with a key it keeps in an
item of the user's keychain. The first time an app reads that item, macOS
asks the user to allow it. Choosing Always Allow records the
app's code signature, so the question does not come back while the signature
stays the same. An ad hoc signature changes with every build, so ad hoc
signed builds are asked again after each rebuild.

`configuration.safeStorage` chooses the behavior, and
`configuration.keychainItem` the item:

| Policy | Behavior |
|---|---|
| `.automatic` (default) | `.keychain` when the app is signed with a team identity, such as an Apple Development or Developer ID certificate; `.mockKeychain` when it is unsigned or ad hoc signed. |
| `.keychain` | Always use the keychain, as Chrome does. |
| `.mockKeychain` | Use a fixed key and never touch the keychain (`--use-mock-keychain`). Nothing is protected at rest; use it for development, demos and tests. |

| `keychainItem` | Item |
|---|---|
| `.application` (default) | The app's own: service "`<bundle identifier>` Safe Storage", account "`<bundle identifier>`". Other apps built on Chromium cannot read it. |
| `.chromium` | Chromium's "Chromium Safe Storage", shared by every app built on stock Chromium or CEF that names no other. |
| `.named(service:account:)` | An item of your choice, for instance one several of your apps share. |

The item holds the key, so a different item means a different key:
cookies and passwords a profile saved under the old item cannot be read
under the new one, and Chromium drops them. Choose the item before you
ship. `keychainItem` applies only while Chromium uses the keychain; the mock
keychain of ad hoc builds has no item.

`cef bundle` signs with your Apple Development or Developer ID identity
when the keychain has one; [bundling](bundling.md#distribution) lists what
each kind of signature allows.

#### Upgrading profiles from CEF 156

Chromium 158 uses a different encryption key for custom macOS data directories,
including CefSwift's per-app default. Plan for users to sign in to sites again
after upgrading an existing profile. Chromium discards unreadable cookies on
first use. Other data encrypted with the old key, such as saved passwords,
may also be unreadable. CefSwift keeps Chromium's new key protection enabled.

In an upgrade test with ad hoc signing, persistent cookies were lost across all
three profiles. Browsing history and local storage survived. Team-signed keychain
profiles were outside that test. [Chromium's key selection](https://chromium.googlesource.com/chromium/src/+/refs/tags/158.0.8127.89/chrome/browser/browser_process_impl.cc)

### Enterprise policies

Chromium applies the policies an administrator manages for Chrome
(`HomepageLocation`, `PasswordManagerEnabled`, `URLBlocklist`, …) only
from a preferences domain the app names:

```swift
configuration.enterprisePolicy = .applicationBundleIdentifier   // or .domain("com.google.Chrome")
```

| `enterprisePolicy` | Domain |
|---|---|
| `.disabled` (default) | None: no policies apply. |
| `.applicationBundleIdentifier` | The app's bundle identifier, which an administrator manages as they would `com.google.Chrome`. |
| `.domain(_:)` | Another domain, such as Chrome's, to follow what is managed for Chrome. |

Values a configuration profile forces (`/Library/Managed Preferences`)
are mandatory policies: users cannot change them. Values in the user's
own preferences for the domain, such as `defaults write <domain>
ShowHomeButton -bool true`, are recommended policies: they set the
default, which users can change. On a Mac that is not managed, Chromium
ignores the policies it counts as sensitive. `chrome://policy`, in a
Chrome-style page, lists what applies. The app's own `UserDefaults`
are not policies unless the domain is the app's and the names are
Chromium's.

### Signing and capabilities

`CefRuntime.shared.capabilities` (also `CefAppCapabilities.current`)
describes what the running app's signature, entitlements and Info.plist let
Chromium do, so the app can adapt its UI:

```swift
let capabilities = CefRuntime.shared.capabilities
if !capabilities.webAuthnAuthenticators.contains(.iCloudKeychain) {
    // Offer the app's own passkeys (CefPasskeyController) instead.
}
```

| Property | Value |
|---|---|
| `signature` | `.unsigned`, `.adHoc`, `.development`, `.developerID`, `.appStore` or `.other` (a certificate without an Apple team). `.appStore` is diagnostic only, like `isAppSandboxed`. |
| `teamIdentifier` | The team of an Apple certificate, else nil. |
| `isHardenedRuntime` | From the signature's flags. |
| `isAppSandboxed` | From the entitlements. Diagnostic only: the App Sandbox is not supported with official CEF builds and bundling refuses it, so a bundled app never reports `true` ([App Sandbox](bundling.md#app-sandbox)). |
| `entitlements`, `keychainAccessGroups` | The entitlements the signature grants. |
| `usageDescriptions` | The `NS…UsageDescription` keys in the Info.plist. |
| `webAuthnAuthenticators` | `.securityKey`, `.hybrid`, `.iCloudKeychain`: Chromium's native WebAuthn authenticators the app's signature and configuration make it eligible for. Not proof that one is attached or that the user will authorize it. |
| `canLoadWidevine` | Whether the base helper can load Google's Widevine CDM: false for a team-signed hardened helper without `disable-library-validation` (the `protectedMedia` capability). |
| `resolvedSafeStorage(_:)` | The safe-storage policy Chromium gets for a configured one. |

At start-up CefSwift logs one line (subsystem `CefSwift`) naming what the
signature leaves out, such as "safe storage uses a mock keychain".
`swift package cef doctor <App.app>` reports the same for a bundle on disk.

### Preferences

`preferences` sets Chromium preferences, the settings behind
`chrome://settings`, by dotted name. Each applies to every profile when the
profile is first used, or once at start-up to the few preferences Chromium
keeps for the whole app:

```swift
configuration.preferences["credentials_enable_service"] = false   // per profile: no password manager
configuration.preferences["webkit.webprefs.default_font_size"] = 18
configuration.preferences["browser.confirm_to_quit"] = false      // application-wide
```

To read or change them later, use a profile's `preferences` for
per-profile settings ([Profiles](#profiles)), and the runtime's for
application-wide ones:

```swift
let confirms = CefRuntime.shared.preferences.value(named: "browser.confirm_to_quit")?.boolValue
try CefRuntime.shared.preferences.setValue(false, named: "browser.confirm_to_quit")
```

`value(named:)` returns `nil` for an unknown name. `setValue(_:named:)`
throws `CefError.operationFailed` for an unknown name or a value of the wrong
type, and restores the default when passed `nil`. Values are `CefJSON`,
which accepts Swift literals.

`CefProfile.preferences` and `CefRuntime.shared.preferences` also give
preferences typed keys, observation and their state. A `CefPreferences.Key`
names a preference with the Swift type of its value; the common ones are
static members, and `Key<Bool>("dotted.name")` makes others:

```swift
let preferences = profile.preferences
try preferences.set(false, for: .savesPasswords)
let size = preferences[.defaultFontSize]                 // Int?
try preferences.set(["de", "en-US"], for: .acceptLanguages)
try preferences.reset(.acceptLanguages)                  // its default again

for await languages in preferences.observe(.acceptLanguages) {
    print(languages ?? [])                               // now, then on each change
}
```

`canSet(_:)` is `false` for a preference an enterprise policy manages or a
command-line switch set; Chromium does not say which of the two.
`isDefault(_:)` tells whether anything set a preference. Chromium has no
call that reads a default while another value is set, so to see one,
`reset(_:)` the preference. `observe(_:)` yields the value first, then each
change, from Chromium's settings pages as well as from your code, for as
long as you iterate it.

### Relaunching

Only one process can use a data directory, so an app runs as a single
instance. When it is launched again while running, from the command line or
by another app, the new process hands its arguments to the running one and
exits. The running app is brought to the front and
`CefRuntime.shared.onRelaunch` receives the new launch's arguments, without
the program path, and its working directory:

```swift
CefRuntime.shared.onRelaunch = { arguments, workingDirectory in
    let urls = arguments.compactMap(URL.init(string:)).filter { $0.scheme != nil }
    if urls.isEmpty { openTab(nil) } else { urls.forEach(openTab) }
}
```

Resolve relative file paths against `workingDirectory`. Without a handler,
a relaunch only brings the app to the front.

## Pages

`CefPage` is the model of one page: an `@Observable` object with the
page's state and the commands you can send it. Create it, bind views to it,
and hand it to a view or window. Chromium creates the underlying page
when it is first shown.

| Kind | Members |
|---|---|
| State | `url`, `title`, `isLoading`, `estimatedProgress`, `canGoBack`, `canGoForward`, `favicon`, `faviconURL`, `zoomLevel`, `isFullscreen`, `statusText`, `downloads`, `findResult`, `mediaCapture` (`.video`, `.audio`: what the page captures now), `draggableRegions` ([title bars in web content](#title-bars-in-web-content)), `frames`, `state` (`.pending`, `.live`, `.closed`) |
| Navigation | `load(_:)` (returns a `CefNavigation`), `goBack()`, `goForward()`, `backForwardList`, `go(to:)` ([back/forward list](#back-and-forward)), `reload(ignoringCache:)`, `stopLoading()`, `waitUntilLoaded(timeout:)` ([waiting for a load](#waiting-for-a-load)) |
| Page | `isAudioMuted`, `zoom(_:)`, `canZoom(_:)`, `defaultZoomLevel`, `exitFullscreen()`, `replaceMisspelling(with:)`, `learnSpelling(_:)`, `text(of:)`, `source(of:)`, `find(_:backwards:caseSensitive:)` (its `findResult` has the match's `selectionRect`), `stopFinding(clearingSelection:)`, `findSession` (an observable find-bar model), `print()` (Chromium's printing, which in Chrome style is Chrome's print preview, not the system dialog), `pdf(configuration:)`, `printToPDF(at:configuration:)` ([PDF](#pdf)), `snapshot()` |
| JavaScript | `evaluateJavaScript(_:timeout:)`, `evaluateJavaScript(_:as:timeout:)`, `executeJavaScript(_:)`, `addUserScript(_:)`, `removeUserScript(_:)` |
| DevTools | `devTools`, `showDevTools(inspecting:)`, `closeDevTools()`, `isShowingDevTools` |
| Lifetime | `ready()`, `close(force:)` |
| Memory | `isDiscarded`, `discard()`, `restore()`, `discardBlockers()`, `discardSnapshot`, `lifecycle`, `lifecycleChangedAt` ([discarding](#discarding-pages)) |
| Relations | `delegate`, `configuration`, `profile`, `opener`, `popupFeatures`, `hostWindow` |

Options are fixed at creation:

```swift
var pageConfiguration = CefPage.Configuration()
pageConfiguration.profile = .persistent(id: "work", displayName: "Work")
pageConfiguration.content.javaScript = .disabled
let page = CefPage(url: URL(string: "https://swift.org")!, configuration: pageConfiguration, delegate: policy)
```

Most policy belongs to the page's `profile` and reaches every page in it,
those Chromium opens itself included: request filters, scheme handlers,
user scripts, bridges, attachments, permissions and downloads. The page's
configuration adds its own or overrides the profile's; see
[What is configured where](#what-is-configured-where).

`content` holds Chromium's per-page web preferences
(`cef_browser_settings_t`): `javaScript`, `images`, `webGL`,
`localStorage` and `webFonts` (`.automatic` or `.disabled`),
`clipboardAccess` (`.automatic`, `.copy`, or `.copyAndPaste`, which lets
the page read the clipboard: for your own content only), `fonts` (the
families for the CSS generic families) and `defaultEncoding`. A popup
Chromium opens gets its opener's. Font sizes are the profile's
`webkit.webprefs` preferences: in CEF 156 they win over a page's own.

`CefIOActor` runs on Chromium's IO thread, which carries every request
and message between processes: never block it. `CefFileActor` runs on
Chromium's sequence for blocking work the user waits on, such as reading
files.

`favicon` is the page's icon as an `NSImage`, downloaded at up to 32 points
from the address in `faviconURL`. Both are `nil` until the page reports an
icon, and become `nil` again when a new main-frame document starts loading.
For pages that are not open, CefChromium has
[`profile.history.favicon(for:size:)`](#bookmarks-history-and-suggestions).

`zoomLevel` is 0 for 100%, and each step of 1 scales the page by 20%. You can
set it, and it follows the zoom Chromium applies: the level it remembers for
each site, restored as the page moves between sites, and Chrome's zoom
commands. CEF does not report zoom changes, so CefKit reads the level back
after navigations, zoom commands and changes made through `zoomLevel`; other
changes show up at the next navigation. In a windowed page, pinching
magnifies the page without changing `zoomLevel`. A level set before the
page exists applies to its first page, as `isAudioMuted` set early
applies once it exists.

`zoom(.zoomIn)`, `zoom(.zoomOut)` and `zoom(.reset)` step through Chrome's
preset factors (90%, 100%, 110%, 125%, …) as the View menu does, and
`canZoom(_:)` says whether a step can be taken, for enabling menu items.
`defaultZoomLevel` is the level a page opens at with no site-specific one.
The level stays CEF's logarithmic one; a factor is `pow(1.2, zoomLevel)`.

`exitFullscreen()` takes the page out of fullscreen, for an app's own
command: a Chrome-style page leaves on Escape and the window's green
button by itself, an Alloy-style one needs the app to ask.

`CefRuntime.shared.securityDisplayString(for:)` formats a URL as Chromium
shows a site to people deciding whether to trust it: scheme and host
only, no default port, and an internationalized domain in Unicode only
where that is safe from look-alikes (otherwise Punycode). Use it for an
address bar's security view or a permission prompt, never to parse.

A page holds its `delegate` weakly, as `WKWebView` does. Keep a strong
reference to the delegate for as long as the page lives; a delegate
created inline, as in `CefPage(url: url, delegate: Policy())`, is
released at once and the page falls back to the default decisions.

A page you create lives until you call `close()`. Unless you pass
`force: true`, the page's `beforeunload` handler can ask the user to stay.
After `state` becomes `.closed`, create a new `CefPage` to browse again.

### Waiting for a load

`load(_:)` returns the `CefNavigation` it started. Await it to continue
once that page has loaded:

```swift
let result = try await page.load(url).waitUntilLoaded(timeout: .seconds(30))
print(result.url as Any, result.httpStatus ?? 0)
```

`waitUntilLoaded(timeout:)` on the page waits for whatever it loads
now, and returns at once when it has loaded already. It suits a page
just created, a reload, or a page that navigates by itself:

```swift
let page = CefPage(url: home)
// …once a view or window shows it:
try await page.waitUntilLoaded(timeout: .seconds(30))
```

CEF gives navigations no identity of their own. The navigation a
`CefNavigation` stands for is the first main-frame navigation Chromium
starts as a direct load after `load(_:)` was called; links, scripts,
reloads and history steps do not count as it. Each wait ends in exactly
one of these ways:

| Outcome | What the wait returns or throws |
|---|---|
| The document committed and its `load` event ran | `CefLoadResult`: the final `url` after redirects, the `httpStatus` |
| A server redirect, or a script or `<meta>` refresh navigating before the page finished | Part of the same navigation; `url` is where it ended |
| Only the fragment differs from the page shown | Finishes as the address changes, with `isSameDocument` set |
| A network or HTTP-level failure | The `CefLoadError` the delegate's `didFailLoad` gets |
| No new page: a download, a 204 or 205 response, `stopLoading()`, the delegate cancelling it | `CefLoadError` with `isCancellation` (`ERR_ABORTED`) |
| Another `load(_:)`, a link, a script, back or forward starts first | `CefError.navigationSuperseded` |
| The renderer crashed while the document loaded (`chrome://crash` included) | `CefError.renderProcessTerminated(_:)` |
| The page closed | `CefError.pageClosed` |
| `timeout` ran out | `CefError.timedOut`; the navigation goes on |
| The waiting task was cancelled | `CancellationError`; the navigation goes on |

The browser-wide `waitUntilLoaded(timeout:)` follows a superseded
navigation to the one that replaced it, so it ends only when the page
has settled; when the last navigation failed, it throws that error, even
if the page settled earlier. A page not created yet waits for its
first page, and a discarded page is restored first. A load asked of a
page that is still being created, setting up or discarded starts once
it can, and is not superseded by the page's own set-up.

### PDF

`pdf(configuration:)` renders the page as PDF data, and
`printToPDF(at:configuration:)` writes it to a file. A
`CefPage.PDFConfiguration` starts from the user's Page Setup: the paper
size of `NSPrintInfo.shared`, portrait, Chromium's default margins,
backgrounds printed, and a tagged PDF, which assistive apps read in order,
with an outline made from the page's headings.

```swift
var configuration = CefPage.PDFConfiguration()
configuration.isLandscape = true
configuration.margins = .uniform(36)                     // points
configuration.pageRanges = [1...2, 5...5]
configuration.footerTemplate = """
    <div style="font-size: 9px; margin: auto">
      <span class=pageNumber></span> / <span class=totalPages></span>
    </div>
    """
let data = try await page.pdf(configuration: configuration)
```

Sizes and margins are in points. `prefersCSSPageSize` uses the size a
page's `@page` rule asks for instead of `paperSize`; a page whose rule
gives a size keeps that size's orientation whatever `isLandscape` says.
Header and footer templates fill in elements with the classes `date`,
`title`, `url`, `pageNumber` and `totalPages`; give them a font size, since
Chromium sets none. A page range past the last page, or ranges that leave
no page, make the call throw.

### Attachments

`CefPage.Configuration.attachments` adds code of your own that sets up
every page made with the configuration, and `CefProfile.attachments`
every page of a profile, before the page's own: objects adopting
`CefPageAttachment`. CefKit tells each one when Chromium has created a
page, when a discarded page is created anew, and when a page
closes. One attachment serves every page made with its configuration,
popups included, since a popup gets its opener's configuration, so keep
what belongs to one page keyed by the page:

```swift
final class ConsoleRecorder: CefPageAttachment {
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    func pageDidCreate(_ page: CefPage) async {
        let messages = page.devTools.events("Runtime.consoleAPICalled")
        try? await page.devTools.send("Runtime.enable")
        tasks[ObjectIdentifier(page)] = Task {
            for await message in messages { print(message["type"].stringValue ?? "") }
        }
    }

    func pageDidClose(_ page: CefPage) {
        tasks.removeValue(forKey: ObjectIdentifier(page))?.cancel()
    }
}
```

| Member | Called |
|---|---|
| `pageDidCreate(_:) async` | Once Chromium has created the page. Before its first page starts loading only when an attachment `preparesBeforeFirstDocument`. |
| `pageDidRestore(_:) async` | Once a page discarded by closing it is created anew; its page loads again after this returns. Domains enabled through `devTools` are on again by then and event streams go on, but what the old Chromium page held, such as scripts added with `Page.addScriptToEvaluateOnNewDocument`, is gone. |
| `pageDidClose(_:)` | When the page has closed, before its DevTools session ends, once, after the other calls. Also for a page that closed before every attachment was told of its creation. Not for a discard. |
| `preparesBeforeFirstDocument` | `false` by default. `true` holds the first page until `pageDidCreate(_:)` returns. |

When an attachment `preparesBeforeFirstDocument`, the page starts on
`about:blank` and loads its page once every attachment has been told of
its creation; `ready()` waits for that, and DevTools calls and JavaScript
the attachment makes meanwhile go through. Without such an attachment,
`ready()` means the page exists and can be used: it does not wait for
attachments, which are told of the creation as the page becomes
ready, and one of them may still be setting up when `ready()` returns.
After a discard, `ready()` waits for every `pageDidRestore(_:)`. A native popup cannot be held
that way, since Chromium creates it and runs its first document at once.
So a popup, tab or window the delegate lets Chromium open
(`.allowNativePopup`) opens instead in a page CefKit creates with the
opener's configuration. It arrives as a native popup does
(`page(_:didOpen:)`, then `onPopup` or a window of its own), but the
page cannot script it: `window.open` returns `null`, the popup has no
`window.opener`, and a blank popup is refused. Browsers Chromium opens
without a page asking, such as a tab from Chrome's own UI, have the
default configuration, so only their profile's attachments set them up. [Passkeys](#passkeys) are
built this way.

## Showing a page

`CefWebView` shows a page in SwiftUI:

```swift
struct Reader: View {
    @State private var page = CefPage(url: URL(string: "https://swift.org")!)

    var body: some View {
        CefWebView(page)
            .navigationTitle(page.title)
            .toolbar {
                Button("Back", systemImage: "chevron.left", action: page.goBack)
                    .disabled(!page.canGoBack)
            }
    }
}
```

`CefWebView(_:)` never closes the page you give it, so the page
survives the view leaving and re-entering the hierarchy and can move to
another view. `CefWebView(url:configuration:)` creates and owns its page,
loads a new URL when `url` changes, and closes the page when the view
goes away.

`CefPage.Configuration.rendering` picks how the page draws:

| Rendering | How it draws | Use |
|---|---|---|
| `.windowed` (default) | Chromium's own `NSView` inside yours. Chromium handles input, IME and accessibility. | Most embedding. The app cannot read or redraw the page's pixels. |
| `.offscreen` or `.offscreen(frameRate:)` | Frames composited in a layer of the app's. | SwiftUI content and effects over the page, transforms with input that follows, thumbnails; see [Animating a page](#animating-a-page). |

Views embed pages in the Alloy runtime style, which has no `chrome://`
pages, extensions or history. For those, use a
[`CefWindow`](#chrome-style-windows).

### Background

Where a page paints nothing, as before its first paint, behind a page
with no background of its own, and in the area a resize uncovers until
the page repaints, the page shows its canvas: opaque white, as in
Chrome and `WKWebView`, whatever the app's or the system's appearance. A
page that opts into a dark color scheme (`color-scheme: dark`, or
`light dark` while the app's appearance is dark) gets Chromium's dark
canvas, as in Chrome. The view behind Chromium's, which shows until its
first paint, has the same color, so a page opens without a dark flash.

A Chrome-style page (`CefWindow`) is the exception: Chromium leaves
its page's canvas transparent and paints the window theme's web-contents
color behind it, which follows the app's appearance. CefKit sets that
color to the canvas color, so unstyled pages stay white, but a dark page
with no background of its own shows the canvas color there too.

`backgroundColor` changes the canvas, in every kind of page. Chromium
paints only an opaque canvas, so its alpha is ignored. An offscreen page
can be see-through instead, showing what is behind the view, with
`drawsBackground = false`, as `WKWebView`'s; the page's own backgrounds
still paint:

```swift
var overlay = CefPage.Configuration()
overlay.rendering = .offscreen
overlay.drawsBackground = false
```

Windowed and Chrome-style pages keep an opaque canvas: CEF lets only a
page it renders offscreen paint a transparent one.

### In AppKit

`CefWindowedPageView` and `CefOffscreenPageView` are the `NSView`s
`CefWebView` hosts its pages in. They are in `CefKit`, so an AppKit app
depends on the `CefKit` product and imports neither SwiftUI nor
`CefSwiftUI`. Pick the view that matches the page's `rendering`:

```swift
import AppKit
import CefKit

@MainActor
final class BrowserWindowController: NSWindowController {
    let page = CefPage(url: URL(string: "https://swift.org")!)

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1024, height: 768),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false)
        super.init(window: window)
        window.contentView = CefWindowedPageView(page: page)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}
```

Chromium creates the page once its view is in a window. A view never
closes its page: call `close(force:)` when you are done with it.
Assigning another browser to `page` shows that one instead, and moving a
live page to another view keeps its document. A page shows in one view at
a time: the view it leaves sets its own `page` to nil, and no longer
hosts it, resizes it, forwards input or answers accessibility for it. To
draw frames or host a windowed page in a view of your own, see
[Offscreen rendering](#offscreen-rendering) and `page.host(windowedIn:)`.

`page.stopHosting(in: host)` withdraws a page from a host without
closing it: a creation waiting for the profile to load is dropped, a
windowed page's native view leaves the host, and an offscreen page
stops painting. It does nothing unless `host` is the page's current
host, so a host that has been replaced cannot take the page from the
newer one. Host it again to show it.

### Offscreen rendering

Offscreen pages need `configuration.isOffscreenRenderingEnabled = true`.

```swift
var pageConfiguration = CefPage.Configuration()
pageConfiguration.rendering = .offscreen(frameRate: 120)
pageConfiguration.allowsBackForwardNavigationGestures = true
let page = CefPage(url: url, configuration: pageConfiguration)
```

Pinch and smart magnify change `zoomLevel`. Set
`CefPage.Configuration.forwardsRawTouchEvents = true` to send trackpad touches to the
page instead of interpreting them as gestures.

`page.offscreenFrameRate` starts as the rendering's rate and can change
while the page runs, from 1 to 240: a game's menu at 30 and its play at
120. While Low Power Mode or the Mac's heat lowers offscreen rates
(`CefRuntime.shared.energyPolicy`), the lower of the two applies.
`setNeedsDisplay()` asks Chromium to paint the whole view again
(`invalidate`), with the next frame:

```swift
page.offscreenFrameRate = 30
page.setNeedsDisplay()
```

Offscreen pages cannot open native popup windows: a request that would
open one loads in the same page instead (see
[Navigation and new windows](#navigation-and-new-windows)).

To draw offscreen frames in a view of your own, adopt `CefOffscreenHost` and
call `page.host(offscreenIn:size:)`. The host receives frames, cursors,
IME ranges and drags; CefKit shows context menus over the host view (see
[Context menu](#context-menu)). A frame's `IOSurface` comes from
Chromium's pool and is valid only during the call: Chromium renders later
frames into it, even while a layer still shows it, so copy it into a
surface of your own before returning, as `CefOffscreenPageView` does
with a Metal blit (see [Frame ownership](architecture.md#frame-ownership)).
In return the host drives the page as AppKit drives a view:

- Lifecycle: `hostViewDidResize()`, `hostViewDidHide()`,
  `hostViewDidUnhide()`, `hostViewDidBecomeKey()`, `hostViewDidResignKey()`,
  `hostViewDidChangeBackingProperties()`, and `hostViewDidMove()` when the
  view's window moves.
- Input: `sendMouseMove(to:modifiers:)`,
  `sendMouseDown(at:button:clickCount:modifiers:)`,
  `sendMouseUp(at:button:clickCount:modifiers:)`,
  `sendMouseExit(at:modifiers:)`, `sendScrollWheel(at:delta:modifiers:)`,
  `sendKeyEvent(_:)`, `sendTouchEvent(_:)`.
- Text input: `setMarkedText(_:selectedRange:replacementRange:)`,
  `insertText(_:replacementRange:)`, `unmarkText(keepingSelection:)`,
  `cancelComposition()`.
- Drag and drop: `draggingEntered(…)`,
  `draggingUpdated(at:modifiers:allowedOperations:)`, `draggingExited()`,
  `performDrop(at:modifiers:)` and `draggingSessionEnded(at:operation:)`,
  which mirror `NSDraggingDestination` and `NSDraggingSource`.

With CEF 158, `sendTouchEvent(_:)` also delivers touch sequences to web
content in a focused windowed page. Use coordinates relative to the
top-left of the page view and keep each contact's ID stable until it ends
or is cancelled.

The page's tooltips (a `title` under the mouse) reach the host through
`offscreenDidChangeToolTip(_:)`; `CefOffscreenPageView` shows them as
its own `toolTip`, as AppKit does for any view (see [Tooltips](#tooltips)).

### Animating a page

A page animates with SwiftUI's springs and transitions and AppKit's
animator like any view: SwiftUI sets the view's frame and its containers'
transforms, opacity, masks and filters on every display refresh, and the
page follows. What differs between the renderings is what the page can do
while that happens ([how it works](architecture.md#animating-pages)).

| Animation | Offscreen | Windowed |
|---|---|---|
| Size (`frame`, a split view's divider, a window's live resize) | Lays out once per refresh by default; the last frame, stretched, covers the view until the next arrives | Lays out live, as `WKWebView` does; Chromium's frame arrives a few refreshes behind a spring, and until it does the page's canvas shows where it has not reached: white, or the dark canvas of a page that opts into a dark color scheme (give an animated page `color-scheme: light` and a background of its own to keep that area light) |
| `scaleEffect`, `rotationEffect`, `offset` | Exact; clicks land where the page shows them | Applied to Chromium's layers by the window server; clicks land (macOS 27, which converts them through the transform) |
| `rotation3DEffect` | Exact; clicks that reach the view land on the page point under them | Applied to Chromium's layers; clicks land at the untransformed point |
| `opacity`, `clipShape`, corner radius, `shadow`, `blur` | Exact, on the app's own layer | Applied to Chromium's layers by the window server |
| Moving between containers (`matchedGeometryEffect`), `.transition` | Arrives showing its last frame; the view it leaves keeps that frame while it animates out | Chromium's view moves to the new view and shows there at once; the view it leaves shows the canvas color while it animates out |
| SwiftUI content over the page | Drawn above it, and takes its clicks | Takes its clicks; placed above the page's layers, which Chromium's GPU process draws |

Which rendering for which interface:

| Interface | Rendering |
|---|---|
| A page that fills a window or a pane, an app whose interface is web content | Windowed: no copy, Chromium's own input and accessibility |
| A page under transforms, 3D, blur, masks, or SwiftUI effects you need exact | Offscreen |
| Thumbnails, an overview grid, live previews, a zoomable canvas of pages | Offscreen, with `offscreenPageSize` |
| A card that expands to fill the window, a page that moves between layouts | Offscreen, so it never shows blank and can lay out once at the final size |
| A page whose transparent parts show the app behind it | Offscreen with `drawsBackground = false` |

While an offscreen page's size animates, `offscreenResizePolicy` says when
it lays out. `.live`, the default, lays out at every size, once per run-loop
pass. `.scaleThenSettle` keeps the layout and stretches the last frame
while the size keeps changing, and lays out once it has been still for a
few refreshes (and at most four times a second until then): the choice for
heavy pages, many pages animating at once, or a size that springs back and
forth.

```swift
struct ExpandingPage: View {
    @State private var page: CefPage = {
        var configuration = CefPage.Configuration()
        configuration.rendering = .offscreen
        return CefPage(url: URL(string: "https://swift.org")!, configuration: configuration)
    }()
    @State private var expanded = false

    var body: some View {
        CefWebView(page)
            .offscreenResizePolicy(.scaleThenSettle)
            .frame(width: expanded ? 720 : 360, height: expanded ? 520 : 240)
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .onTapGesture { withAnimation(.spring(duration: 0.5)) { expanded.toggle() } }
    }
}
```

`offscreenPageSize` lays the page out at a size of its own, whatever its
view's size, and `offscreenFramePlacement` places the frame in the view:
`.stretch` (the default), `.aspectFit`, `.aspectFill` or `.topLeading`.
Clicks, scrolling, the IME candidate window, `<select>` popups, context
menus and accessibility frames all follow the placed frame. A grid of live
previews lays every page out at a desktop size and fits it to its card:

```swift
CefWebView(page)
    .offscreenPageSize(CGSize(width: 1280, height: 800))
    .offscreenFramePlacement(.aspectFit)
    .aspectRatio(1.6, contentMode: .fit)
    .clipShape(.rect(cornerRadius: 12, style: .continuous))
```

For a card that expands to the full window, set the page size to the
final size and the placement to `.topLeading` before the animation: the
page lays out once, and the growing card reveals it. Clear both when it
ends. The Gallery's Animation demo shows each of these, with the policy
to toggle and a graph of the time between refreshes.

In AppKit the same properties are on `CefOffscreenPageView`, and the
view's layer takes a corner radius and a continuous corner curve like any
layer-backed view's:

```swift
import AppKit
import CefKit

@MainActor
func makePreview(of page: CefPage) -> NSView {
    let view = CefOffscreenPageView(page: page)
    view.pageSize = CGSize(width: 1280, height: 800)
    view.framePlacement = .aspectFit
    view.resizePolicy = .scaleThenSettle
    view.layer?.cornerRadius = 12
    view.layer?.cornerCurve = .continuous
    return view
}
```

A page has one host. When an offscreen page moves to another
`CefOffscreenPageView`, the new view shows the frame the old one
showed until the page paints there; with `keepsLastFrameWhenMoved` (which
`CefWebView` turns on) the old view keeps that frame too, inert, until it
is given another browser, so a cross-fade between the two never shows a
blank view. A windowed page's frames cannot be kept: its view moves.

A windowed page shows the page's `backgroundColor` wherever Chromium's
frame does not yet cover its view, as when the view grows faster than
Chromium lays out. Set it to the colour of your page's background, as a
dark web interface would, and that edge does not show.

### Title bars in web content

An app whose window chrome is web content, a music player's or a chat
client's, marks its title bar with the CSS property
`-webkit-app-region: drag`, and its buttons inside it with `no-drag`, as
Electron apps do. `page.draggableRegions` lists the regions the page
declares, in the page's view points with a top-left origin, and
`page.isDraggable(at:)` says whether a point is in one (the last region
that contains it decides). `CefWindowedPageView` and
`CefOffscreenPageView` move their window when a drag starts in a
draggable region, and zoom or minimize it on a double click as the user's
"Double-click a window's title bar" setting says; the page does not get
those clicks. A host view of your own asks `isDraggable(at:)` and calls
`NSWindow.performDrag(with:)`.

```swift
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                      styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                      backing: .buffered, defer: false)
window.titlebarAppearsTransparent = true
window.titleVisibility = .hidden
window.contentView = CefWindowedPageView(page: page)
```

```css
header { -webkit-app-region: drag; height: 38px; padding-left: 78px; }
header button { -webkit-app-region: no-drag; }
```

### Tooltips

`page.tooltip` is the page's tooltip while one shows: its `text` (a
`title` attribute's, which can run over several lines) and the pointer's
`location` in the host view (top-left origin; Chromium gives no anchor of
its own). It is observable, and goes when the pointer moves off, the page
navigates, the page closes or is discarded, and, in an offscreen
page, when the user scrolls or types or the view loses key status.

`page.tooltipPolicy` says who shows it:

| Policy | Offscreen (`CefOffscreenPageView`) | Windowed and Chrome style |
|---|---|---|
| `.automatic` (default) | The view's own `toolTip`, with AppKit's look, delay and placement. | Chromium's own tooltip. |
| `.custom` | Nothing: the app shows `page.tooltip`. | Nothing: `on_tooltip` answers that the app shows it. |

With `.custom`, draw the tooltip yourself, for example over an offscreen
`CefWebView`, where SwiftUI content can sit above the page; keep it out of
hit testing so the page still gets the pointer:

```swift
CefWebView(page)
    .overlay(alignment: .topLeading) {
        if let tooltip = page.tooltip {
            Text(tooltip.text)
                .font(.callout)
                .padding(6)
                .background(.regularMaterial, in: .rect(cornerRadius: 6))
                .offset(x: tooltip.location.x, y: tooltip.location.y + 18)
                .allowsHitTesting(false)
        }
    }
    .onAppear { page.tooltipPolicy = .custom }
```

Only `title` text comes this way. A page's own tooltips (a `popover`, an
`interestfor` target, CSS) are page content and already show in the page;
the tooltips of Chromium's own interface, such as a `CefWindow`'s toolbar
buttons, are Chromium's. A windowed page's document is drawn by Chromium's
GPU process into layers SwiftUI's overlays are placed above; clicks on
such an overlay reach it, not the page, but SelfTest cannot read a
windowed page's pixels to check what shows, so for a windowed page
prefer a view or window of your own above it. SelfTest measures the offscreen cases; the windowed
and Chrome-style ones need the real pointer, which an unattended run does
not move.

When the page moves to another host, or `stopHosting(in:)` withdraws it,
the host hears `offscreenDidStopHosting(_:)`: stop calling the page
from then on. The new host gets the whole page painted again.

`CefOffscreenPageView` is the reference implementation.

### Swipe navigation

With `CefPage.Configuration.allowsBackForwardNavigationGestures`, a two-finger swipe that
starts sideways (when the system's "Swipe between pages" setting allows it)
and the dedicated navigation swipe go back and forward, in `CefWebView`,
both renderings, and in `CefWindow`, where Chrome's own swipe
handling does the work. It is off by default everywhere.

While a swipe is in progress, `page.navigationGestureProgress` moves from
0 toward -1 (back) or 1 (forward); at ±1 and beyond, releasing navigates.
Draw an indicator of your own from it. In a `CefWindow`, Chromium shows its
own arrow unless `CefPage.Configuration.showsChromiumNavigationGestureIndicator`
is turned off; lay yours over the page with `pageOverlay` (or
`setPageOverlay(_:)` in SwiftUI). Over a `CefWebView`, an `.overlay` does
it, in both renderings:

```swift
CefWebView(page)
    .overlay {
        let progress = page.navigationGestureProgress
        Image(systemName: progress < 0 ? "chevron.left" : "chevron.right")
            .padding(12)
            .background(.regularMaterial, in: .circle)
            .frame(maxWidth: .infinity, alignment: progress < 0 ? .leading : .trailing)
            .opacity(min(1, abs(progress)))
            .allowsHitTesting(false)
    }

pageConfiguration.showsChromiumNavigationGestureIndicator = false   // a CefWindow
window.setPageOverlay { MyIndicator(page: window.page) }
```

In AppKit, place a view of your own over `CefWindowedPageView` or
`CefOffscreenPageView`, as a sibling above it, and have it return `nil`
from `hitTest(_:)`. The Browser example's `SwipeIndicator` is a complete
one: a chevron that slides in from the edge, resists past the commit
point and fills with the accent color once releasing navigates.

A view claims a swipe as it begins, when there is history in its direction,
so the page does not also scroll sideways; in a `CefWindow`, Chrome
lets the page scroll first and swipes only at its edge.

### Offscreen accessibility

VoiceOver, Voice Control, Full Keyboard Access, Accessibility Inspector and
UI tests read an offscreen page as they read a windowed one. The view is an
`AXGroup` whose child is the page's `AXWebArea`, and below it are the
page's headings, links, buttons, text fields, checkboxes, lists, tables,
images, landmarks and frames, with their frames on screen, hit testing,
keyboard focus, and the notifications assistive apps follow (focus, value,
selected text, layout, load complete and live-region announcements).

Chromium builds the tree only when something reads it, because keeping it
costs renderer time and memory on every change. `offscreenAccessibility`
decides when:

| Value | The tree is built |
|---|---|
| `.automatic` (default) | When VoiceOver is running, when an assistive app first asks the view for its children, hit-tests it or asks for its focused element, or when an app sets `AXEnhancedUserInterface` or `AXManualAccessibility` on the application, as Voice Control and automation tools do. It then stays on for the page's lifetime. |
| `.enabled` | From creation. |
| `.disabled` | Never. The page is a single element. |

```swift
pageConfiguration.offscreenAccessibility = .enabled
```

`setAccessibilityEnabled(_:)` turns the tree on or off at any time,
whatever the option says, and `isAccessibilityEnabled` reports it.

Actions from assistive apps reach the page as the user's own input would:
pressing clicks the element's centre, incrementing and decrementing press
the arrow keys, and setting a text field's value selects its text and
inserts the new text as an input method does. Focusing an element and
scrolling it into view use the DevTools protocol's `DOM.focus` and
`DOM.scrollIntoViewIfNeeded`.

A host of your own reads the same model: `page.accessibilityTree` is a
`CefAccessibilityTree` of `CefAccessibilityNode`s with frames in view
points, `offscreenAccessibilityTreeDidChange(_:)` reports each change, and
`page.performAccessibilityAction(_:on:)` carries out actions. For tests
and diagnostics, `CefOffscreenPageView.didPostAccessibilityNotification`
reports every notification the view posts.

### Keyboard focus

`CefWindowedPageView` and `CefOffscreenPageView` take part in the
window's key-view loop like any control. Tab from the control before the
view focuses the page's first focusable element, Shift-Tab from the control
after it the page's last. Tab past the page's last element (or Shift-Tab
past its first) moves on to the next (or previous) key view outside the
page's view:

```swift
nameField.nextKeyView = browserView
browserView.nextKeyView = sendButton
```

Chromium reports a page giving up focus natively (`on_take_focus`). It has
no call for focusing a page's first or last element, so entering the page
clears its focused element with one `blur()` in the page's main world and
presses Tab (or Shift-Tab) for it. An offscreen view of your own calls
`hostViewDidBecomeKey(selecting:)` with the window's
`keyViewSelectionDirection` from `becomeFirstResponder()`.

## Discarding pages

A page the user is not looking at can give back its memory
while staying in your UI. Discarding ends the page's renderer process; the
page keeps its `url`, `title` and `favicon`, and loads the page again
as soon as it is shown, navigated or used. `isDiscarded` is observable, so
a tab can fade while it sleeps:

```swift
Image(nsImage: page.favicon ?? fallbackIcon)
    .opacity(page.isDiscarded ? 0.4 : 1)
```

CefKit provides the capability; when to use it is your app's policy.
CefKit never discards a page on its own:

```swift
do {
    try await tab.discard()
} catch .blocked(let blockers) {
    print("kept loaded:", blockers)          // [.visible], [.playingAudio], …
}
```

A policy such as "sleep tabs hidden for an hour, and every hidden tab when
memory is low" takes a timer, a `DispatchSource.makeMemoryPressureSource`,
and how long each page has been hidden, which `lifecycle` and
`lifecycleChangedAt` tell:

```swift
for page in CefRuntime.shared.pages
where page.lifecycle == .hidden && .now - page.lifecycleChangedAt > .seconds(60 * 60) {
    try? await page.discard()
}
```

The Browser example's Memory Saver (`Examples/Sources/Browser/Features/TabDiscarding`)
is a complete one, with exemptions left to the app: a tab the user pinned is
never passed to `discard()`.

Only a page that is off screen can be discarded: a window tab that is
not selected, a hidden or minimized window, or a `CefWebView` that is
hidden or out of a visible window. `discardBlockers()` lists what keeps a
page loaded, and `discard()` throws `CefPage.DiscardError.blocked` with the
same set:

| Blocker | When |
|---|---|
| `.visible` | The page is on screen. |
| `.exempt` | Chromium protects the tab: an extension, pinning, or a setting or enterprise policy. |
| `.notLoaded` | The page is not open yet, is loading, or shows DevTools itself. |
| `.playingAudio` | The page plays sound, or did in the last minute. |
| `.capturingMedia` | The page uses the camera, microphone or screen capture, or is cast. |
| `.formInteraction` | The user typed into the page or changed its form fields. |
| `.beforeUnloadHandler` | A frame of the page, the main one or an `iframe`, has a `beforeunload` listener or `onbeforeunload` handler. |
| `.devToolsOpen` | The page's DevTools window is open. |
| `.downloading` | A download it started is in progress. |
| `.pictureInPicture`, `.connectedToDevice` | Picture in picture; a Bluetooth or USB device. |
| `.unknown(reason)` | CefKit could not tell: a check failed or timed out, Chromium gave a reason CefKit does not know, or Chromium cannot tell this tab from another with the same address and title. |

A page that is shown, starts loading or navigates while it is being
discarded stays loaded, and `discard()` throws.

Every blocker but `.beforeUnloadHandler` is something Chromium or CefKit
knows natively; that one reads the page's listeners through the DevTools
Protocol, and no check reads the page's content. Chrome-style pages get
Chromium's own discard rules, which cover audio, form input, picture in
picture and devices in every frame. A `CefWebView` page gets audio and
form input from where Chromium's rules read them, its performance
manager: sound from any frame, media element or Web Audio (a muted
element does not count) now or in the last minute, and form fields the
user changed or text they typed. It never reports `.exempt`,
`.pictureInPicture` or `.connectedToDevice`. The facts come from
Chromium's internal `chrome://discards` page in a hidden service host,
which starts on the first check (0.2 to 1.5 s) and closes 30
seconds after the last; while it runs a check takes about a millisecond.
If a CEF update changes that page's interface, the check reports
`.unknown` and the page stays loaded.

`.beforeUnloadHandler` is asked of the DevTools Protocol in both runtime
styles, for every frame, since Chromium runs `beforeunload` in each: a
listener added or removed after load, `window.onbeforeunload`, and
handlers in same-site and cross-site `iframe`s all count. It is asked
last, only when no other blocker applies, so a page that is visible,
playing audio or holding form input is never asked, and a set with
another blocker may lack `.beforeUnloadHandler`. Asking attaches the
page's DevTools session if nothing else had (see
[Compatibility with bot protection](#compatibility-with-bot-protection));
it enables no domain and takes a few milliseconds. CEF keeps a session
attached until the page closes, or is discarded by closing it, and has
no call to detach it, so a policy that polls hidden tabs leaves attached
only those that got that far.

`discard()` itself could find `beforeunload` natively in a `CefWebView`,
by closing the Chromium page without forcing it and answering "stay"
when the page asks, but that runs the page's `beforeunload` handlers while
it is hidden, which Chrome's own discarding never does and a page can
observe; so it uses the same checks as `discardBlockers()`.

`restore()` loads a discarded page at once, even while it is hidden. The
delegate hears `pageWillDiscard(_:)`, while the page can still be read,
then `pageDidDiscard(_:)`, and `pageDidRestore(_:)` when the page
starts loading again. `discardSnapshot` is an image of the page taken
just before it was discarded, for a tab preview or to show while it loads.

What a discard keeps:

| | `CefWindow`, Chrome UI windows | `CefWebView` |
|---|---|---|
| URL, title, favicon, zoom, profile, delegate | Kept | Kept |
| Back/forward list | Kept | Starts again from the current page |
| Scroll position | Restored | Lost |
| Form input not yet submitted | Lost | Lost |
| Bridges and user scripts | Work as before | Installed again |
| `devTools` event streams | Keep delivering | Keep delivering; enabled domains are enabled again |
| Other DevTools session state | Kept | Lost (overrides, scripts added through `devTools`) |
| `identifier` | Kept | A new one |
| Offscreen accessibility tree | — | Emptied, and built again when the page loads |

A Chrome-style page is discarded by Chromium itself and comes back when
its window is shown. A page in a view is discarded by closing its
Chromium page and creating a new one in the same view; it stays in
`CefRuntime.shared.pages` meanwhile. Quitting with discarded pages
needs nothing special.

## Lifecycle and energy

`page.lifecycle` says whether the user can see a page and whether it
has their input, following the web's Page Lifecycle. It is observable, and
the page's `document.visibilityState` agrees with it:

| `lifecycle` | `visibilityState` | When |
|---|---|---|
| `.active` | `visible`, and `document.hasFocus()` | On screen, in the key window of the active app, with focus in the page's view |
| `.passive` | `visible` | On screen without focus |
| `.hidden` | `hidden` | Its window is covered, minimized or ordered out, the app is hidden, its tab is not selected, or its view is hidden or out of a window |
| `.discarded` | — | Discarded to free memory |

```swift
Text(page.title)
    .foregroundStyle(page.lifecycle.isVisible ? .primary : .secondary)
```

A hidden page draws nothing and runs no animation frames, in every kind
of host: for a page in one of your views, CefKit hides Chromium's view
while its window is minimized or ordered out or the app is hidden, which
Chromium does not notice by itself. You do not need to do anything for it.
Chromium also keeps App Nap off for your app and watches memory pressure
and sleep itself.

`CefRuntime.shared.energyPolicy` lowers offscreen pages to 30 frames a
second while Low Power Mode is on or the Mac reports serious thermal
pressure, which roughly halves the CPU time an animated page takes. Turn
it off for content that must stay smooth:

```swift
CefRuntime.shared.energyPolicy = .disabled
CefRuntime.shared.energyPolicy = CefRuntime.EnergyPolicy(reducedOffscreenFrameRate: 45)
```

Windowed and Chrome-style pages draw at the display's rate in any
case.

Chromium's main-thread work runs in your app's run loop through
Chromium's own message loop, as in Chrome: Chromium wakes the main thread
when work arrives or one of its timers is due, and not otherwise, also
during menus, window drags and modal sessions. Start the runtime before
the app's run loop (`CefSwiftApp` does; an AppKit app calls
`CefRuntime.shared.initialize(configuration:)` in `main`, before
`NSApp.run()`), and `-[NSApplication stop:]` ends `run()` as usual. A
runtime started later, from inside a running app, still works, but its
app's outermost loop no longer ends with `stop:`.

`Configuration.messageLoop = .external` uses CEF's external message pump
instead, which an app whose run loop CefKit must not wrap can choose. It
polls: each call waits up to 10 ms for work due within that time, and
since CEF does not report the timers Chromium's main thread sets for
itself, CefKit also looks for due work on its own, 30 times a second for
a quarter of a second after each request, then every
`energyPolicy.idleMessageLoopInterval` (250 ms), so such a timer can run
that late. In the Browser example with 16 tabs that keep changing their
titles, the browser process took about 35 % of a core with it, against
22 % with Chromium's loop; idle, 0.7 % against 0.4 %
([design notes](design-notes.md#chromes-arrangement-in-swiftui)):

```swift
var configuration = CefRuntime.Configuration()
configuration.messageLoop = .external
CefRuntime.shared.energyPolicy.idleMessageLoopInterval = nil  // look 30 times a second
```

## Processes

`CefRuntime.shared.taskManager` is Chromium's task manager: an `@Observable`
list of the app's processes and what runs in them, with CPU and memory,
as Chrome's Task Manager shows them.

```swift
struct TaskList: View {
    private let manager = CefRuntime.shared.taskManager

    var body: some View {
        Table(manager.tasks) {
            TableColumn("Task", value: \.title)
            TableColumn("Memory") { task in
                Text(task.memory.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .memory) } ?? "–")
            }
        }
    }
}
```

Each `CefTaskManager.Task` has a `kind` (`.page`, `.gpu`, `.renderer`,
`.utility`, `.serviceWorker`, …), Chromium's `title`, `cpuUsage` in percent
of one core (up to `processorCount` × 100), `memory` and `gpuMemory` in
bytes (`nil` until Chromium has measured them), and `canTerminate`.
`terminate(_:)` ends a task's process, as End Process does; the pages it
showed report `page(_:renderProcessDidTerminate:)`. Chromium does not
end the app's own process.

`tasks` refreshes every `refreshInterval` (one second) while something
reads it: a view showing it, or code that reads it again within two
intervals. When nothing does, it stops, and Chromium stops measuring.
`refresh()` takes one snapshot at once.

The figures belong to processes, and several tasks can share one: tabs of
one site in one renderer, a page and its workers. Tasks of one process
report the same figures and the same `process`; `processes` groups them,
and `CefTaskManager.Process.estimatedTotalMemory(of:)` counts each process
once. Chromium's API names no process, so the grouping is an estimate:
CefSwift groups the consecutive renderer tasks with identical measured
figures, which is what the tasks of one process have. Two separate
renderers that report the same figures side by side are grouped as one,
which undercounts the total, and tasks not measured yet stay apart. Show
the grouping; do not decide anything by it.

`taskManager.task(for: page)` is the task of the renderer showing a
page's document, and `taskManager.pages(in:)` lists the pages in the
same estimated process, so a page's memory is that process's memory
shared with those pages.

### Unresponsive pages

A page whose renderer has not handled input for 15 seconds, such as one
stuck in a loop, is unresponsive: `page.isResponsive` turns `false`
until it responds again or its process ends. Chrome-style pages show
Chromium's “Page Unresponsive” dialog. Other pages ask the delegate,
whose default is a native sheet offering Wait and Force Reload:

```swift
func pageIsUnresponsive(_ page: CefPage) async -> CefUnresponsivePageDecision {
    .reload   // .wait asks again later if the page still does not respond; .terminate ends it
}
```

Set `CefPage.Configuration.unresponsivePages` to `.delegate` to have
Chrome-style pages ask the delegate too, instead of showing Chromium's
dialog. A page that responds again before you answer withdraws the
question: the task is cancelled and the default sheet dismisses itself.
So do a navigation, closing the page, and a second notification while
the first is still open, which replaces it; an answer to a withdrawn
question is ignored. `.reload` reloads only when the renderer it was asked
about ends, never a later one.

## JavaScript

```swift
let count = try await page.evaluateJavaScript("document.links.length").intValue
let size = try await page.evaluateJavaScript("({w: innerWidth, h: innerHeight})", as: Size.self)
```

`evaluateJavaScript(_:)` runs in the main frame's own JavaScript context,
waits for a returned promise, and returns the value as `CefJSON`. The `as:`
form decodes it into any `Decodable` type. An exception thrown by the script
arrives as `CefJavaScriptError`, and so does a navigation that replaces the
page before the result is ready. `executeJavaScript(_:)` runs a script
without waiting for a result.

A script that may never settle takes a `timeout`. When it runs out, the
call throws `CefError.timedOut`; only the wait ends, and the script, with
any promise it returned, goes on running in the page:

```swift
do {
    let ready = try await page.evaluateJavaScript("app.whenReady()", as: Bool.self, timeout: .seconds(5))
    print(ready)
} catch CefError.timedOut {
    print("still waiting for the page")
}
```

The frame variants, `evaluateJavaScript(_:in:timeout:)` and
`evaluateJavaScript(_:as:in:timeout:)`, take one too.

Some web APIs need a user gesture: opening a popup, entering fullscreen,
starting audio, a `beforeunload` prompt. `evaluateJavaScript(_:userGesture:
true)` runs the script as if the user had just clicked. Only the DevTools
Protocol can do that, so it attaches `devTools` to the page; see
[Compatibility with bot protection](#compatibility-with-bot-protection).
In Chromium 158, a gesture-based fullscreen request also requires the page
view to have keyboard focus. Focus the hosted view before evaluating the script.

### Frames

`page.frames` lists the page's frames connected to a renderer: the main
frame first, then each `iframe` in the order it attached. `mainFrame` is
the top-level one. Each `CefFrame` has an `id`, its `url`, the `name` of
its `iframe`, `isMain`, its parent's `parentID`, and its `origin`: what the
browser process establishes from its own record of the frame's address,
as the bridge does for its callers (`about:blank` and `srcdoc` frames have
their parent's, `nil` when the address gives an opaque one). The list is
observable and follows Chromium's frame events: an `iframe` appears when it
attaches and goes when it is removed, and a frame's `url` follows its
navigations. A cross-site navigation of the main frame replaces it with a
new frame.

```swift
for frame in page.frames where !frame.isMain {
    let title = try await page.evaluateJavaScript("document.title", in: frame)
    print(frame.url as Any, title)
}
```

`evaluateJavaScript(_:in:)` and `executeJavaScript(_:in:)` run a script in
one frame, cross-site frames in other renderer processes included, as the
main-frame versions do. An evaluation in a frame that is gone, or that
goes while the script runs, throws `CefError.frameDetached`.

`text(of:)` and `source(of:)` read a frame's text (as `innerText` renders
it) and its HTML (the document as it is now, serialized) natively from
the renderer, without running script in the page; with no frame, the main
frame's:

```swift
let words = try await page.text().split(whereSeparator: \.isWhitespace).count
```

`load(_:)` also takes a `URLRequest`, to send a method, headers and a
body (`httpBody`), as a form posting would. CEF allows it only from a
page of the request's own origin (otherwise Chromium ends the renderer),
so the navigation fails at once, sending nothing, unless the main frame
is already on that origin:

```swift
var request = URLRequest(url: URL(string: "https://example.com/search")!)
request.httpMethod = "POST"
request.httpBody = Data("q=chromium".utf8)
try await page.load(request).waitUntilLoaded()
```

### User scripts and style sheets

User scripts run in every document, before the page's own scripts: a
profile's in every page of the profile, Chromium's own included, and a
page's own after them:

```swift
profile.userScripts = [CefUserScript(source: "window.appVersion = '1.2'")]
pageConfiguration.userScripts = [
    // At document start the page has no <body> yet; this one waits for it.
    CefUserScript(source: "document.body.dataset.app = 'yes'", matching: ["https://*.example.com/*"],
                  excluding: ["https://login.example.com/*"], injectionTime: .documentEnd),
    .styleSheet("header { display: none }", matching: ["https://news.example/*"]),
]
```

- `matching:` limits a script to URLs that match one of the patterns as a
  whole, where `*` stands for any run of characters, and `excluding:` keeps
  it out of URLs that match one of those. A script with either list runs
  inside a function, so its top-level declarations are not global.
- `injectionTime: .documentEnd` runs the script when the document has been
  parsed (`DOMContentLoaded`), before the page's own listeners for it.
- `frames: .mainFrame` runs it in top-level documents only; by default it
  runs in every frame, cross-site frames included.
- Scripts share the page's globals: CEF's API has no isolated worlds.
- `CefUserScript.styleSheet(_:matching:includingShadowRoots:)` adds CSS. With
  `includingShadowRoots` (the default) its rules also apply inside every
  shadow root, including roots whose component sets its own
  `adoptedStyleSheets`.
- `page.addUserScript(_:)` adds a script after creation and
  `page.removeUserScript(_:)` takes one of the page's own away; a change
  to `profile.userScripts` reaches every page of the profile. Each applies
  from the next document on: a document already loaded keeps what a
  removed script, or a removed style sheet, did until it reloads.
- A page in a window Chromium opens by itself (a ⌘-clicked link from a
  Chrome-style window, `chrome.windows.create`, a tab dragged out) has no
  CefKit `extra_info`, and CEF connects its frames only once their first
  document has committed: its profile's scripts and bridges apply from its
  second document on. Native popups, and tabs Chromium opens inside a
  window CefKit made, get them from the first.
- An exception a user script throws is logged on the page's console as
  `CefUserScript: <message> (line <n>)`, which `page(_:didLog:)`
  receives.

A selector cannot cross a shadow boundary, even when the rules reach inside
shadow roots. If `#row` lives in the shadow root of `settings-section`, the
selector `settings-section #row` matches nothing; write `#row`.

### Bridge

`CefBridge` exposes Swift methods to JavaScript as functions that return
promises. Arguments and results are JSON's kinds of values plus bytes, so
any `Codable` type works, and an `ArrayBuffer` argument or a `Data` result
travels as bytes: an `ArrayBuffer` in the page, `Data` in Swift. Typed
arrays reach Swift as objects; pass their `buffer`.

```swift
struct Person: Codable { var name: String }

let bridge = CefBridge(name: "app")
bridge.handle("greet") { (person: Person) in "Hello, \(person.name)!" }
bridge.handle("save") { (document: Document, call: CefBridge.Call) in
    guard call.origin == "https://app.example.com" else { throw AppError.forbidden }
    try documents.save(document)
}

var pageConfiguration = CefPage.Configuration()
pageConfiguration.bridges = [bridge]
// Or for every page of a profile, Chromium's own included:
profile.bridges = [bridge]
```

```js
const reply = await app.greet({ name: "Ada" });
const stop = app.on("themeChanged", theme => apply(theme));
```

- The global exists before any page script runs, in every frame `access`
  permits, cross-site frames and popups included.
- A handler that throws rejects the promise.
- `bridge.emit("themeChanged", theme)` delivers an event to `app.on`
  listeners, in the top-level document of every page the bridge is attached
  to or of one (`to: page`), and `bridge.emit(_:_:to:in:)` to one frame,
  such as the one a call came from (`call.frame`).
- A page's own bridge of the same name as one of its profile's takes its
  place in that page.
- `CefBridge.Call` describes the caller: `page`, `method`, `origin` and
  `frame`, the calling `CefFrame`. The browser process establishes the origin from its own
  record of the frame's address, so neither a page nor a compromised
  renderer can claim another one. `about:blank` and `srcdoc` frames have
  their parent's origin and a `blob:` document the origin in its address.
  Where the address cannot confirm an origin (`data:` documents, sandboxed
  ones, a popup's first `about:blank`) the origin is `"null"`, which no
  `.origins` list matches.
- Values travel as `JSON.stringify` would write them: own enumerable
  properties, read through the page's getters. A getter that throws
  rejects the call with its exception instead of sending part of the
  value. Values nest at most 64 deep, and a call's payload holds at most
  1 GiB and 16 Mi values; past those, the call is rejected.

Handlers run with your app's privileges, so `bridge.access` decides where
the global exists:

| Access | Documents that get the bridge |
|---|---|
| `.mainFrame` (default) | Top-level documents. |
| `.origins(["https://app.example.com"])` | Documents from the listed origins, in any frame, including their `about:blank`, `srcdoc` and `blob:` subframes. Never `data:` or sandboxed documents. `"file://"` matches a top-level `file:` page only, not `file:` subframes or frames inside them, since CEF cannot tell a sandboxed one apart; the same holds for custom schemes registered with `.local`. A custom scheme without `.standard` has no origin to list. |
| `.anyFrame` | Every document. Use it only for pages that show nothing but your own content. |

A document outside `access` has no global and no way to reach the bridge.
Calls are checked again in Swift against the caller's origin and frame. A change to `access` applies to calls at once and to
the global from the next document load:

```swift
bridge.access = .origins(["app://start"])   // only your start page
```

## Decisions

`CefPageDelegate` covers what observation cannot: decisions and one-time
events. Every method has a default, so implement only the ones you need.
Decisions Chromium can wait for are `async`: present your own UI, await the
user, and return.

```swift
final class Policy: CefPageDelegate {
    func page(_ page: CefPage, decidePermissionFor request: CefPermissionRequest) async -> CefPermissionDecision {
        await askUser(about: request.kinds, from: request.origin.absoluteString) ? .allow : .deny
    }

    func page(_ page: CefPage, runJavaScriptDialog dialog: CefJavaScriptDialog) async -> CefJavaScriptDialogResponse {
        // Keep the native sheet for everything but alerts.
        dialog.kind == .alert ? .accept() : await CefDialogPresenter.present(dialog, in: page.hostWindow)
    }
}
```

| Method | Default |
|---|---|
| `page(_:runJavaScriptDialog:) async` | Native sheet |
| `page(_:confirmLeavingPage:) async` (`beforeunload`) | Native sheet |
| `page(_:decidePermissionFor:) async` | Hands the request to the profile's delegate (`CefProfileDelegate`), which denies by default. Asked only when the site settings leave the request to the user; see [Permissions](#permissions) |
| `page(_:credentialFor:) async` (HTTP and proxy authentication) | Native sign-in sheet; see [HTTP authentication](#http-authentication) |
| `page(_:shouldProceedDespite:) async` (certificate errors) | `false`: the load is cancelled |
| `page(_:selectClientCertificateFor:) async` | Native sheet; asked only with `CefPage.Configuration.clientCertificates = .delegate`, otherwise Chromium's picker. See [Client certificates](#client-certificates) |
| `pageIsUnresponsive(_:) async` | Native sheet; Chrome-style pages show Chromium's dialog instead. See [Unresponsive pages](#unresponsive-pages) |
| `page(_:decidePolicyFor:)` (main frame and subframes) | `.allow` |
| `page(_:decideWindowOpenFor:)` | `CefWindowOpenDecision.default(for:)` |
| `page(_:decideExternalProtocolFor:) async` | Native sheet (`CefExternalProtocolPresenter`); `.deny` when no app handles the scheme. See [Links to other apps](#links-to-other-apps) |
| `page(_:handleKeyEvent:isBeforePage:)` | `false` |
| `page(_:runContextMenu:for:) async` | Native menu at the click (`CefContextMenuPresenter`); see [Context menu](#context-menu) |
| `page(_:handleChromeCommand:disposition:)` | `false`: Chrome runs the command |

An `async` decision that stops mattering before you answer is cancelled:
a dialog, permission or certificate decision when the page
navigates away, and every decision when the page closes. The task
running your method is cancelled and its answer is ignored; the default
sheets dismiss themselves.

Events: `pageDidCreate(_:)`, `pageDidClose(_:)`, `page(_:didOpen:)`
(a popup or DevTools page opened on this page's behalf, which inherits
the delegate), `page(_:didFinishLoadWithStatus:)`,
`page(_:didFailLoad:)`, `page(_:didLog:)` and
`page(_:renderProcessDidTerminate:)`. Downloads have no event: each
`CefDownload` is observable, and the profile and page list them
([Downloads](#downloads)).

`CefDialogPresenter` provides the native sheets behind the defaults, so your
delegate can keep them for some cases.

### Permissions

A permission request goes to the page's delegate, whose default hands it
to the page's profile: `CefProfileDelegate.profile(_:decidePermissionFor:in:)`,
which denies unless the app sets a profile delegate. A profile delegate
decides for every page of the profile, pages Chromium opens itself
included, and a page's own delegate decides for that page instead:

```swift
final class ProfilePolicy: CefProfileDelegate {
    func profile(_ profile: CefProfile, decidePermissionFor request: CefPermissionRequest,
                 in page: CefPage) async -> CefPermissionDecision {
        guard request.isMainFrame else { return .deny }
        return await askUser(about: request.kinds, from: request.origin.absoluteString) ? .alwaysAllow : .deny
    }
}

let profilePolicy = ProfilePolicy()
CefProfile.default.delegate = profilePolicy   // held weakly, as a page's delegate is
```

A `CefPermissionRequest` has the `kinds` asked for, the asking `origin`
and the page's `topLevelOrigin`, both URLs as `CefSiteSettings` takes them,
`isMainFrame`, and the asking `frame` where CEF names it (camera,
microphone and screen capture; for the other kinds CEF reports only the
origin). Chromium asks only when the profile's [site settings](#site-settings)
leave a request to the user: the settings are the "check" side, what
Chromium consults without asking anyone, and `.alwaysAllow` or
`.alwaysDeny` stores the answer there.

### Built-in sheets

Every sheet CefSwift shows by default answers a delegate method, so an app
replaces any of them by implementing that method, and keeps the stock one
for some cases by calling its presenter:

| Sheet | Delegate method | Presenter |
|---|---|---|
| `alert`, `confirm`, `prompt` | `page(_:runJavaScriptDialog:)` | `CefDialogPresenter.present(_:in:)` |
| Leaving a page (`beforeunload`) | `page(_:confirmLeavingPage:)` | `CefDialogPresenter.confirmLeaving(isReload:in:)` |
| HTTP sign-in | `page(_:credentialFor:)` | `CefDialogPresenter.requestCredential(for:in:)` |
| Client certificate | `page(_:selectClientCertificateFor:)` | `CefClientCertificatePresenter` |
| Unresponsive page | `pageIsUnresponsive(_:)` | `CefUnresponsivePagePresenter` |
| File chooser | `page(_:runFileDialog:)` | `CefFileDialogPresenter` |
| Download save panel | `CefProfileDelegate.profile(_:decideDestinationFor:)` | `CefDownloadPresenter` |
| Opening another app (`mailto:`, `zoommtg:`) | `page(_:decideExternalProtocolFor:)` | `CefExternalProtocolPresenter` |
| Page tooltip (not a sheet) | `page.tooltipPolicy = .custom`, then show `page.tooltip` | The offscreen view's `toolTip`; Chromium's own elsewhere. See [Tooltips](#tooltips) |
| Context menu | `page(_:runContextMenu:for:)` | `CefContextMenuPresenter` |
| Passkeys | `CefPasskeyDelegate.page(_:decidePasskeyFor:)` | `CefPasskeyPresenter` |

The context menu's Inspect item is a configuration
(`contextMenu.showsInspectElement`), and the offscreen view's accessibility
label (“Web content”) gives way to one set with `setAccessibilityLabel(_:)`.

Their text comes from three places:

- **CefSwift's resource bundles**: the titles, messages and buttons of the
  sheets above, CefKit's in `CefSwift_CefKit.bundle` and CefPasskeys' in
  `CefSwift_CefPasskeys.bundle`, from `Sources/<Target>/Resources/<language>.lproj/Localizable.strings`.
  CefSwift ships English. Foundation picks their language as for every
  bundle an app loads: the app's own, the localization macOS chose for the
  app, when the bundle has it, else English.
- **AppKit**: the OK button of `alert` and of the no-passkey sheet, and
  everything in the open and save panels (file choosers, downloads), in the
  system's language.
- **Chromium**: its own interface (Chrome-style windows, `chrome://` pages,
  its dialogs, its context-menu items, Inspect included), in
  `CefRuntime.shared.locale`, which `configuration.localization` chooses
  (see [Languages](#languages)), with `configuration.stringOverrides` for
  single strings.

With the default `localization`, `.application`, both follow the app's
language: an English-only app shows English sheets and an English
Chromium to a French user, and an app localized in French shows French
ones, once CefSwift has French strings. With `.system`, Chromium follows
the user's languages while the sheets keep the app's.

To add a language to the sheets, add
`Sources/CefKit/Resources/<language>.lproj/Localizable.strings` (and
`Sources/CefPasskeys/Resources/…` for passkeys), a copy of the English file
with its values translated, to CefSwift (a contribution, or a local copy of
the package with `swift package edit`). Keys are the English text; the
comment above each says where it appears and what each `%@` stands for. A
string the new file lacks shows in English. `cef bundle` copies the bundles
into the app's `Contents/Resources`; their languages do not change the
app's `CFBundleLocalizations` (see [Bundling](bundling.md#locale-packs)).
For text of your own, in any language, replace the presenter.

### HTTP authentication

When a site or proxy asks for a user name and password (Basic, Digest,
NTLM), Chromium asks the page's delegate, in both runtime styles:

```swift
func page(_ page: CefPage, credentialFor challenge: CefAuthenticationChallenge) async -> CefCredential? {
    if challenge.isProxy { return CefCredential(username: "proxy-user", password: "proxy-password") }
    return await CefDialogPresenter.requestCredential(for: challenge, in: page.hostWindow)
}
```

`challenge` names the full address of the request (`url`), the server or proxy (`host`,
`port`, `isProxy`), the `realm` and the `scheme` (`"basic"`, `"digest"`,
…). Returning `nil` cancels the sign-in, and the page shows what the
server sent with its 401 or 407. When the server refuses the credentials,
the delegate is asked again with the same challenge. Chromium keeps
accepted credentials for the profile and sends them again without asking.
A request that belongs to no page, such as a service worker's, is
refused. A sign-in still waiting for an answer is cancelled when the page
navigates away or the page closes, and the default sheet dismisses
itself.

`configuration.authenticationPrompt = .chromium` shows Chromium's own
dialog instead, for the whole app, and the delegate is not asked. In a
Chrome-style page the dialog is the `.signIn` surface
([Chromium's own interface](#chromiums-own-interface)) and Chromium's
password manager can fill it. In a `CefWebView` the load first fails with `ERR_INVALID_AUTH_CREDENTIALS`, reported to
`page(_:didFailLoad:)`, and Chromium shows the dialog in a window of its
own; closing such a page leaves the page first, which dismisses that
window (Chromium crashes when the page closes under it).

### Navigation and new windows

`page(_:decidePolicyFor:)` returns `.allow` or `.cancel` for each
navigation of the main frame and of its subframes, redirects included.
A `CefNavigationAction` has the `url`, the navigating `frame` (as it is
before the navigation) and `isMainFrame`, `isRedirect`, `hasUserGesture`
and the `transition`: its `source` (`.link`, `.explicit`, `.formSubmit`,
`.reload`, `.autoSubframe`, `.manualSubframe`, …) and whether it went
`isBackForward`. To handle a URL yourself, cancel it and act; cancelling a
subframe's navigation leaves the rest of the page as it is:

```swift
func page(_ page: CefPage, decidePolicyFor navigation: CefNavigationAction) -> CefNavigationDecision {
    if !navigation.isMainFrame, navigation.url?.host() == "ads.example" { return .cancel }
    return .allow
}
```

`page(_:decideWindowOpenFor:)` routes links with `target=_blank`,
`window.open` and ⌘-clicks. The request has `targetURL`, `disposition`
(`.newForegroundTab`, `.newBackgroundTab`, `.newPopup`, `.newWindow`, …),
`features`, `hasUserGesture`, `isSourceOffscreen` and `isSourceChromeStyle`.
Return one of:

| Action | Effect |
|---|---|
| `.allowNativePopup` | Chromium opens the window or tab itself. Offscreen pages cannot, so for them this acts as `.openInCurrentPage`, or `.deny` without a URL. |
| `.openInCurrentPage` | Loads the URL in the requesting page. |
| `.handled` | You opened it yourself, for example in a new `CefWindow`. |
| `.deny` | Ignores the request. |

`CefWindowOpenDecision.default(for:)`, the default, chooses
`.allowNativePopup` for Chrome-style pages; for other pages it denies
a request without a user gesture, loads the URL in place, and allows a
blank popup only when the page is not offscreen. Return it for requests
you do not handle:

```swift
func page(_ page: CefPage, decideWindowOpenFor request: CefWindowOpenRequest) -> CefWindowOpenDecision {
    guard request.disposition != .newPopup, let url = request.targetURL else { return .default(for: request) }
    openTab(url, inBackground: !request.disposition.prefersForeground)
    return .handled
}
```

Chromium's popup blocker runs before the delegate in both runtime styles:
a `window.open` without a user gesture never reaches
`decideWindowOpenFor`, unless the site's `.popups` setting allows popups
(the default blocks them). An app that wants to see such popups, to offer
"Show blocked popup" or to open them itself, allows the setting and decides
in the delegate. `hasUserGesture` reflects the document's activation at the
time of the request, which can carry over from an earlier interaction.

```swift
profile.siteSettings.set(.allow, for: .popups, origin: URL(string: "https://example.com")!)
```

`default(for:)` then still denies them in an Alloy-style page, where
loading in place would let a script navigate the page away; a Chrome-style
page opens them.

### Back and forward

`page.backForwardList` is a snapshot of Chromium's navigation entries,
shaped like `WKBackForwardList`: `items` oldest first, `currentIndex`,
`currentItem`, `backItem`, `forwardItem`, `backList`, `forwardList` and
`item(at:)`. Each item has its `url`, `displayURL`, `originalURL` (before
redirects), `title`, `httpStatusCode`, `completionDate`, `hasPostData` and
`transition` (its `source`, such as `.link`, `.explicit`, `.formSubmit` or
`.reload`, and whether it `isBackForward`, `isRedirect`, `isDirectLoad`).
Reading the list in a SwiftUI view updates the view as the page
navigates, so a back button's menu is a `ForEach` over `backList`:

```swift
Menu("Back") {
    ForEach(page.backForwardList.backList.reversed()) { item in
        Button(item.title.isEmpty ? item.url?.absoluteString ?? "" : item.title) { page.go(to: item) }
    }
} primaryAction: {
    page.goBack()
}
```

`go(to:)` goes to an item however many steps away in one navigation:
Chromium counts each step from the one still pending, so the pages in
between are never loaded. It returns `false` and does nothing when the
list has changed since the item was read.

### Links to other apps

A URL whose scheme Chromium does not load itself, such as `mailto:`,
`zoommtg:` or `slack:`, reaches
`page(_:decideExternalProtocolFor:)` with a
`CefExternalProtocolRequest`: the `url`, the `frameURL` that asked, and
whether it `isMainFrame`. Return `.allow` to open it with the app macOS
has for the scheme (`request.applicationURL`), or `.deny`. In both runtime
styles Chromium never opens another app itself. The default asks with
`CefExternalProtocolPresenter`'s sheet ("Open “Zoom”?", naming the site),
and denies without asking when no app handles the scheme:

```swift
func page(_ page: CefPage, decideExternalProtocolFor request: CefExternalProtocolRequest) async
    -> CefExternalProtocolDecision
{
    if request.url.scheme == "mailto" { return .allow }
    return await CefExternalProtocolPresenter.present(request, in: page.hostWindow)
}
```

The question is cancelled, and its sheet dismissed, when the page
navigates away.

### Downloads

Downloads belong to the profile, as Chromium keeps them. A download goes
where its profile's `downloadPolicy` says, unless the profile's delegate
decides otherwise. The policy is a setting an app, or its settings window,
sets without writing a delegate:

```swift
profile.downloadPolicy = .ask   // .downloadsFolder (the default), .folder(url), .ask, .disabled
```

| Policy | Effect |
|---|---|
| `.downloadsFolder` | Saves in the user's Downloads folder under the suggested name, numbered (`report (1).pdf`) when the name is taken. The default. |
| `.folder(url)` | The same, in `url`. |
| `.ask` | Shows a save panel for each download, as a sheet on the page's window, proposing the suggested name and type. Cancel cancels the download. |
| `.disabled` | Cancels every download. |

The default is the Downloads folder, as in Safari and Chrome: a download
the user started should arrive without a question, and a panel that opens
on its own would stall an app nobody is watching. `WKWebView` has no
default and makes its delegate choose; CefSwift's delegate methods all
have one, and this is it.

To decide per download, implement
`CefProfileDelegate.profile(_:decideDestinationFor:)`. Its answer wins over
the policy; `CefDownloadDecision.default(for:)` is what the policy would
do. The download's `page` is the page that started it:

```swift
final class Downloads: CefProfileDelegate {
    func profile(_ profile: CefProfile, decideDestinationFor download: CefDownload) async -> CefDownloadDecision {
        if download.mimeType == "application/pdf" { return .ask }
        guard download.url?.host() != "ads.example" else { return .cancel }
        return .default(for: download)
    }
}
```

`.save(to: file)` saves as exactly that file, `.saveInFolder(folder)` under
the suggested name, numbered when taken, `.ask` shows the save panel and
`.cancel` cancels. To show a panel of your own, show it and return
`.save(to:)` with the user's choice, or `.cancel`. `CefDownloadPresenter`
is the stock panel, for a delegate that keeps it for some downloads.

Each download is one observable `CefDownload` for its whole life, updated
as it goes: `url` (after redirects; `originalURL` before), `startDate`,
`endDate` (once completed or cancelled), `suggestedFilename`, `mimeType`, `fileURL` (the file
being written, then the finished file), `receivedBytes`, `expectedBytes`
(`nil` when the server gives no size), `fractionCompleted`,
`bytesPerSecond`, `estimatedTimeRemaining`, the `page` that started it,
and a `state`: `.inProgress`, `.paused`, `.completed`, `.cancelled`, or
`.interrupted(reason)` when an error stopped it. `pause()`, `resume()` and
`cancel()` control it while the page that started it is open; a paused
or interrupted download keeps its controls, so one that `canResume`
continues with `resume()`. `page.startDownload(_:)` starts one.

`page.downloads` lists a page's downloads, oldest first, and
`profile.downloads` those of every page of the profile, so a download
manager reads one list instead of being every page's delegate:

```swift
struct DownloadsList: View {
    let profile: CefProfile

    var body: some View {
        List(profile.downloads.reversed()) { download in
            HStack {
                Text(download.fileURL?.lastPathComponent ?? download.suggestedFilename)
                if download.state == .inProgress {
                    ProgressView(value: download.fractionCompleted ?? 0)
                    Button("Cancel", systemImage: "xmark.circle", action: download.cancel)
                }
            }
        }
    }
}
```

The lists last as long as the app runs, an incognito profile's as long as
the profile. CefSwift keeps no download history across launches; an app
that wants one saves what it needs from `profile.downloads`.
`profile.removeDownloads(where:)` takes entries out of the profile's list
and their pages', and `profile.removeFinishedDownloads()` takes out
every one that cannot go on any more, as a download manager's Clear does;
a download that can still go on (in progress, or paused or interrupted
while its page is open) stays, and no file is deleted.

Code that does not use SwiftUI follows a download with Observation's
`withObservationTracking(_:onChange:)`, or by reading the lists when it
needs them; there is no delegate event for download progress.

### File choosers

An `<input type="file">` or `showOpenFilePicker()` asks the delegate,
with a `CefFileDialog`: its `mode` (`.open`, `.openMultiple`,
`.openFolder`, `.save`), the page's `title`, a `defaultURL`, and the
`acceptedTypes` the page lists, each with its `contentTypes` as `UTType`s.
Return the chosen files, or `nil` to cancel:

```swift
func page(_ page: CefPage, runFileDialog dialog: CefFileDialog) async -> [URL]? {
    if dialog.mode == .open, let recent = recentDocument { return [recent] }
    return await CefFileDialogPresenter.present(dialog, in: page.hostWindow)
}
```

The default, `CefFileDialogPresenter`, shows an `NSOpenPanel` (or
`NSSavePanel`) as a sheet on the page's window, limited to the accepted
types. A page that navigates away closes the panel as Cancel. CefSwift has
no API for opening a file panel on the app's behalf: use `NSOpenPanel`.

### Passkeys

Chromium answers a page's WebAuthn calls, `navigator.credentials.create()`
and `.get()`, with its own dialog and authenticators. The optional
`CefPasskeys` library (`.product(name: "CefPasskeys", package: "CefSwift")`)
answers them instead: attach a `CefPasskeyController` to the page's
configuration ([attachments](#attachments)) with one of two policies.

| Who answers | How |
|---|---|
| Chromium, with its own dialog and authenticators | No controller, the default. |
| Your app, from a `CefPasskeyStore`, through the controller's delegate. Chromium's dialog and authenticators are not used. | `CefPasskeyController(policy: .app(store))` |
| Nobody: every call rejects with `NotAllowedError`. | `CefPasskeyController(policy: .disabled)` |

```swift
import CefPasskeys

let passkeys = CefPasskeyController(policy: .app(CefKeychainPasskeyStore()))
var pageConfiguration = CefPage.Configuration()
pageConfiguration.attachments.append(passkeys)
```

One controller serves every page it is attached to, and a page's popups
get it with their opener's configuration.

A controller takes the calls over through the DevTools Protocol, with a
debugger that stops each document as it starts, and a page can observe
that a debugger is attached
([Compatibility with bot protection](#compatibility-with-bot-protection)).
Use one for pages that show your own or trusted content.

The controller sets each page up before its first document, so a
popup, tab or window the delegate lets Chromium open (`.allowNativePopup`)
opens in a page CefKit creates instead, with the calls taken over from
its first document; the page cannot script it
([attachments](#attachments)). A sign-in flow that posts its result back
to the opener needs Chromium's passkeys: no controller.

Without a controller, what Chromium can offer depends on how the app is
signed and configured. The `passkeys` capability of `cef bundle` adds what
it can ([bundling](bundling.md#features)):

| Authenticator | Needs |
|---|---|
| USB and NFC security keys | Nothing. |
| A phone or tablet (QR code and Bluetooth) | `NSBluetoothAlwaysUsageDescription` in the app's `Info.plist` and, under the hardened runtime, `com.apple.security.device.bluetooth`; and a launch from Finder or `open`, which makes the app responsible for its own Bluetooth access. |
| iCloud Keychain passkeys, through AuthenticationServices | The `com.apple.developer.web-browser.public-key-credential` entitlement, which Apple grants to web browsers on request, in a provisioning profile, and an Apple Development or Developer ID signature. |
| Chromium's own profile passkeys (Touch ID) | Not available: CEF 158 checks for a keychain access group without a team prefix, which no provisioning profile can authorize. |

An ad hoc signed app gets security keys and, with the Bluetooth key,
phones. `CefRuntime.shared.capabilities.webAuthnAuthenticators` lists what the running app gets. Chromium shows its dialog
("Use your security key with example.com") as a window attached to a
`CefWindow`, or as a free-standing window for a `CefWebView`.

With `.app(store)`, the controller's `delegate`, a `CefPasskeyDelegate`
it holds weakly, decides each call while the page waits at it:

```swift
import CefPasskeys

final class PasskeyPolicy: CefPasskeyDelegate {
    func page(_ page: CefPage, decidePasskeyFor request: CefPasskeyRequest) async -> CefPasskeyDecision {
        guard request.hasUserGesture else { return .ignore }   // conditional requests wait
        switch request.kind {
        case .registration:
            return await confirm("Save a passkey for \(request.host)?") ? .createPasskey : .deny
        case .assertion:
            guard let passkey = await choose(from: request.passkeys) else { return .deny }
            return .signIn(with: passkey)
        }
    }
}
```

- `CefPasskeyRequest` has `kind`, `origin` (the calling document's, as
  Chromium reports it), `isMainFrame`, `hasUserGesture` and, for an
  assertion, `passkeys`: the stored passkeys a page on that origin may use,
  most recently used first.
- `.createPasskey` makes a new ECDSA P-256 key pair and saves the passkey,
  with the account the page named, to the store. `.signIn(with:)` signs
  with that passkey and saves its new sign count. Both tell the site the
  user was verified, so verify the user first.
- `.deny` rejects the call with `NotAllowedError` at once. `.ignore`
  leaves it waiting until the page aborts it or its timeout passes, which
  suits conditional requests (passkeys offered in an autofill list).
- The page stays stopped at its call until you answer, as it does for
  `alert()`. JavaScript you evaluate in it meanwhile waits too. When the
  page navigates away or the page closes first, the task running your
  method is cancelled and its answer is ignored.
- Without a delegate, `CefPasskeyPresenter.present(_:in:verifier:)`
  answers: it ignores
  requests without a user gesture, shows a sheet naming the site (with an
  account menu when several passkeys fit), and verifies the user before
  answering. The verifier, `CefUserVerifier.deviceOwner` by default, asks
  for Touch ID or the account password through `LAContext` and returns a
  `CefUserVerification`: `.verified`, `.failed`, or `.unavailable(_:)`
  on a Mac that cannot verify its user. Only `.verified` answers the
  request; anything else refuses it. Pass your own `CefUserVerifier` to
  verify another way or to treat `.unavailable` differently, and in tests,
  so that no system prompt appears.

Store failures fail closed. Before it asks the delegate about a
registration, the controller calls the store's `checkAvailability()` (by
default a read of `passkeys()`), and before an assertion it reads the usable
passkeys; if either throws, the call rejects with `NotAllowedError`
without asking. A save happens after Chromium has handed the page its
answer, so a save that fails cannot reject the call: the site holds a
credential whose key the store does not. Every store failure reaches
`page(_:passkeyStoreDidFail:)` as a `CefPasskeyStoreError` with its
`operation` (`.checkAvailability`, `.read`, `.save`) and, for a save, the
`passkey` that was not saved, so the app can keep it another way or tell
the user; the default logs it.

`CefPasskey` holds the credential ID, `relyingPartyID`, `userHandle`,
`userName`, `userDisplayName`, the PKCS #8 `privateKey`, `signCount` and
dates. List and remove passkeys through the store, for a settings screen:

```swift
import CefPasskeys

let store = CefKeychainPasskeyStore()
let saved = try await store.passkeys()
try await store.remove(saved[0])
```

| Store | Keeps passkeys |
|---|---|
| `CefInMemoryPasskeyStore` | In memory, until it is released. For tests and private browsing. |
| `CefKeychainPasskeyStore(service:accessGroup:)` | In the data protection keychain, one item per passkey, available while the Mac is unlocked and never synced. Needs a team signature with a provisioning profile, which gives the app the `com.apple.application-identifier` entitlement the data protection keychain checks; an ad hoc signed app gets `errSecMissingEntitlement` (-34018) as `CefError.operationFailed`. It never shows a keychain password prompt. |

Adopt `CefPasskeyStore` (`passkeys()`, `save(_:)`, `remove(_:)`, and
optionally `checkAvailability()`) to keep them elsewhere, such as in a
password manager.

Chrome's settings link to Chromium's password manager from Autofill and
passwords → Passkeys. That tab arrives through
[`onChromeTab`](#tabs-chromium-opens-itself) like the other
password-manager links.

The Browser example has a Passkeys setting (Chromium or the browser
itself, through a `CefPasskeyController`) and lists and removes saved
passkeys in its Settings window (`Features/Passkeys/Passkeys.swift`).

## Context menu

For each right-click, CefKit reads the menu Chromium builds into a
`CefContextMenu`, a value the configuration changes, and shows it the same
way in every page, windowed or offscreen, Alloy or Chrome style: as a
native `NSMenu` at the click, with the system's Services.

With no configuration the menu is Chromium's, titled in Chromium's
language (`CefRuntime.locale`):

- Chrome-style pages (`CefWindow`) show Chrome's menu: Open Link in New
  Tab, New Window and Incognito Window, Save Link As, Copy Link Address,
  the image, audio and video items, Look Up, Search, Create QR Code, Emoji &
  Symbols, spelling suggestions, Speech, Writing Direction, Print, View Page
  Source and Inspect. An item that opens something goes where a page's
  request would: a tab or window to `page(_:decideWindowOpenFor:)`,
  with its disposition (`.newBackgroundTab`, `.newWindow`,
  `.offTheRecord`), one of Chromium's pages to
  [`onChromeTab`](#tabs-chromium-opens-itself), a file to
  the profile delegate's `profile(_:decideDestinationFor:)`.
- Alloy-style pages (views) show CEF's shorter menu (Back, Forward,
  Print, View Page Source, the editing commands, spelling suggestions)
  completed with Chrome's link, image, audio and video items, Look Up and
  Emoji & Symbols, and, in windowed views, Speech and Writing Direction.
  CefKit runs these the same ways: View Page Source and the Open … items
  ask `page(_:decideWindowOpenFor:)`, the Save … As items start a
  download, the Copy … items write to the general pasteboard.

Change the menu with `contextMenu.customize`. Each customization gets the
menu the ones before it left, and what was clicked:

```swift
pageConfiguration.contextMenu.customize { menu, target in
    menu.remove(.viewSource, .print)
    if let link = target.linkURL {
        menu.insert(CefContextMenu.Item("Copy as Markdown") { page, _ in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("[\(page.title)](\(link.absoluteString))", forType: .string)
        }, after: .copyLinkAddress)
    }
    if !target.selectedText.isEmpty {
        menu.appendSection([
            CefContextMenu.Item("Search Notes") { _, target in search(target.selectedText) },
        ])
    }
}
```

- A `CefContextMenu` is its `items`. An item has a `title`, `isEnabled`,
  `isChecked`, and is a command, a `submenu` or a separator
  (`isSeparator`). Chromium's items carry their `command`, a
  `CefContextMenuCommand`; yours have an `action`, which gets the page
  and the target and may `await`. Make yours with
  `CefContextMenu.Item(_:action:)`, `CefContextMenu.Item(_:submenu:)` and
  `.separator`.
- `contains(_:)`, `menu[.saveLinkAs]` (set it to change the item, `nil`
  to remove it), `remove(_:)`, `removeAll(where:)`, `insert(_:after:)`,
  `insert(_:before:)` and `handle(_:with:)` find items in submenus too;
  `appendSection(_:)` adds items below a separator, and `commands` lists
  Chromium's. Separators left at the ends or next to each other, and empty
  submenus, are dropped when the menu shows.
- `CefContextMenuCommand` names Chromium's commands (`.openLinkInNewTab`,
  `.copyImage`, `.lookUp`, `.spellingSuggestion(0)`, `.inspectElement`,
  …) the same in Alloy and Chrome style. Its raw value is Chrome's
  command ID; one CefKit does not name, as a later Chromium may add,
  keeps its value, and its item shows and runs.
- A chosen Chromium item runs natively. To run your own code instead,
  keeping Chromium's title, give the item an action:

```swift
pageConfiguration.contextMenu.customize { menu, _ in
    menu.handle(.openLinkInNewTab) { _, target in openTab(target.linkURL, inBackground: true) }
}
```

- `CefContextMenuTarget` describes the click: `location`, `linkURL`,
  `sourceURL` and `mediaType` (image, video, audio, canvas…), `mediaState`,
  `pageURL`, `frameURL` (in a subframe), `titleText`, `selectedText`,
  `isEditable`, `editing` (what the field allows), `misspelledWord` and
  `spellingSuggestions`. A menu of your own acts on them with
  `page.replaceMisspelling(with:)` and `page.learnSpelling(_:)`.
- `showsInspectElement` adds Inspect where Chromium has none (Alloy
  style). `isEnabled = false` shows no menu.

To show the menu yourself, implement `page(_:runContextMenu:for:)`: it
gets the menu as it will show and returns the item the user chose, or
`nil` for none; CefKit runs it. The value is all a custom `NSMenu` or
SwiftUI menu needs. `CefContextMenuPresenter` is the stock menu:

```swift
final class MenuPolicy: CefPageDelegate {
    func page(_ page: CefPage, runContextMenu menu: CefContextMenu, for target: CefContextMenuTarget) async -> CefContextMenu.Item? {
        // No menu over the app's drawing canvas; the stock menu elsewhere.
        if target.mediaType == .canvas { return nil }
        return await CefContextMenuPresenter.present(menu, for: target, in: page)
    }
}
```

What Chrome has that CEF does not let an Alloy-style menu offer: Loop,
Show Controls and Picture in Picture on media, Copy Video Frame, the
canvas's Save Image As and Copy Image, Search and Lens (Alloy has no
search engine), Translate, Create QR Code, and Speech and Writing
Direction in offscreen views. Use a Chrome-style page for those.

## Chrome-style windows

`CefWindow` is a CEF Views window (`cef_window_t`) with one Chrome-style
page: the full Chrome runtime with `chrome://settings`, `chrome://extensions`, history,
downloads, the password manager, autofill, extensions and PDF viewing.
Chromium provides Chrome style only in windows it creates, so the window owns
its `NSWindow` instead of living in a SwiftUI scene.

```swift
let page = CefPage(url: home, delegate: controller)
var configuration = CefWindow.Configuration()
configuration.tabbingIdentifier = "tabs"
let window = CefWindow(page: page, configuration: configuration)
window.setToolbar {
    NavigationButtons(page: page)   // beside the window buttons
} principal: {
    AddressBar(page: page)          // centered
} trailing: {
    Button("New Tab", systemImage: "plus") { controller.openTab() }
}
window.setTabAccessory { TabIcon(page: page) }   // in the native tab
window.show()
```

A tab accessory is a small view shown in the window's native tab, such as
the page's icon:

```swift
struct TabIcon: View {
    let page: CefPage

    var body: some View {
        if let favicon = page.favicon {
            Image(nsImage: favicon).resizable().frame(width: 16, height: 16)
        } else {
            Image(systemName: "globe")
        }
    }
}
```

The window starts hidden; call `show()`. `CefWindow.all` lists the
open windows and keeps them alive, `close()` closes one (its page's
`beforeunload` handler may keep it open), and `onClose` runs after it is
destroyed. `window.window` is the `NSWindow`: Chromium owns its lifetime,
and its frame, title, ordering and tabbing are yours.

`CefWindow.Configuration`:

| Property | Effect |
|---|---|
| `toolbar` | `.none` (default) shows only the page; `.chrome` shows Chrome's toolbar and omnibox; `.location` shows Chrome's read-only location bar. |
| `frame` | Initial frame in screen coordinates. `nil` centers a 1200 × 800 window. |
| `tabbingIdentifier` | Windows that share one are grouped as native tabs. `nil` keeps the window out of tab groups. |
| `titleFollowsPage` | Keeps the window title in sync with the page, as `title` makes it. On by default. |
| `title` | Makes the window title from the page: by default its page title, or the host while the page has none. Re-run whenever the observable state it reads changes, so `{ $0.title.isEmpty ? "New Tab" : $0.title }` titles blank tabs. |
| `isFrameless` | Removes the title bar and window buttons. |

`CefRuntime.shared.openChromeWindow(url:frame:configuration:delegate:)` opens a
window drawn entirely by Chrome instead, with its tab strip, omnibox and
menus.

### Connection security

`page.connectionSecurity` describes how the page shown was loaded, and
changes as the page navigates:

```swift
if let security = page.connectionSecurity {
    switch security.level {
    case .secure: showLock()
    case .partiallySecure, .notSecure: showWarning()
    case .local: break                      // the app's scheme, a file, a Chromium page
    }
    print(security.protocolVersion as Any, security.certificate?.subject.displayName ?? "")
}
```

`level` sums up `isSecureConnection`, the `certificateStatus` Chromium
found (`.dateInvalid`, `.authorityInvalid`, `.nameMismatch`,
`.extendedValidation`, …) and whether the page `displayedInsecureContent`
or `ranInsecureContent` loaded over HTTP. `protocolVersion` is the TLS
version, `.tls1_2`, `.tls1_3` or `.quic`; Chromium's API gives no cipher
suite. An HTTPS page your own scheme handler serves has no TLS, so it is
`.notSecure`.

A `CefCertificate` has its `subject` and `issuer` (common name,
organizations, country, …), `serialNumber`, `validFrom` and `validUntil`,
the `issuerChain` the server sent, the `sha256Fingerprint`, and the
`subjectAlternativeNames` it covers. `derRepresentation` and
`secCertificate` bridge it to the Security framework, for example to show
the system's certificate sheet:

```swift
import SecurityInterface

if let chain = page.connectionSecurity?.certificate?.secCertificateChain, let window = page.hostWindow {
    SFCertificatePanel.shared().beginSheet(for: window, modalDelegate: nil, didEnd: nil,
                                           contextInfo: nil, certificates: chain, showGroup: true)
}
```

The `CefCertificateError` that `page(_:shouldProceedDespite:)` receives
carries the same `certificate` and its `status`.

### Client certificates

A site can ask for a certificate to identify the user. Chromium lists the
user's identities in the keychain whose issuers the server accepts, and by
default shows its own picker. With `CefPage.Configuration.clientCertificates =
.delegate`, `page(_:selectClientCertificateFor:)` decides instead: the
`CefClientCertificateRequest` has the `host`, `port` and the offered
`certificates`; return one of them, or `nil` to continue without. The
default implementation asks with `CefClientCertificatePresenter`, a native
sheet. Private keys stay in the keychain; Chromium signs with them itself.

### Toolbar and window

`setToolbar(leading:principal:trailing:)` gives the window a unified
title-bar toolbar laid out as Safari's is: `leading` beside the window
buttons, `principal` centered, `trailing` at the far edge. Each is a
native toolbar item, whose views sit side by side, and the native tab bar
appears beneath the toolbar when the window joins a tab group.
`setToolbar(principal:)` sets only the centered view. Installing a toolbar
keeps the window's frame.

The builder closures run once, when you call the method, and the views they
build stay live: SwiftUI updates them as the observable state they read
changes. Put views that read page state in a `View` type of their own,
such as `NavigationButtons` above, so they read the state in `body`; a value
read in the closure itself is captured once. Call `setToolbar` again to
replace the toolbar.

`setToolbar`, `setTabAccessory(_:)` and `topAccessory` take effect as soon
as the `NSWindow` exists, which is immediately for a window you create. For
other setup that needs the `NSWindow`, `withWindow(_:)` runs a closure at
the same moment. All of them do nothing once the window has closed.

Around the page:

```swift
window.topAccessory = statusBanner                                    // an NSView between title bar and page
window.contentInsets = NSEdgeInsets(top: 0, left: 6, bottom: 6, right: 6)
window.contentCornerRadius = 10                                       // the page as an inset, rounded card
```

`topAccessory` sits outside Chromium's view hierarchy, so focus, key
equivalents and menus behave as in any AppKit window. `contentInsets`
reserves space around the page for native views; the window background
shows around a page with insets or rounded corners.

Over the page, `pageOverlay` takes one view of your own (`setPageOverlay(_:)`
from SwiftUI): a swipe indicator, a status bubble, a banner. It is sized to
the page, clipped to its corners, and never receives events, so clicks and
scrolls reach the page. To show several, put them in one view:

```swift
window.setPageOverlay {
    ZStack {
        LinkStatus(page: window.page)     // views that read the page's state in body
        MyIndicator(page: window.page)
    }
}
```

As with the toolbar, the closure runs once: views in it that show page
state read it in their own `body`.

### Tabs

Each `CefWindow` holds one page, a Chromium window of one tab. For
tabs that are Chromium's own, use `CefChromeWindow`
([Chromium's tabs](#chromiums-tabs-windows-tabs-and-groups)). With
`CefWindow`, a tabbed interface is one window per tab, grouped by a shared
`tabbingIdentifier`. To show the "+" button in the
native tab bar, implement `newWindowForTab(_:)` in your app delegate. To put
a new tab in a specific group, call `addTabbedWindow(_:ordered:)` on a window
of that group with the new `window.window`.

### Popups

When a page in a `CefWindow` opens a popup (`window.open` with window
features, sign-in flows) and the delegate lets Chromium open it, the popup
arrives through `onPopup` as a hidden `CefWindow` of its own, still
connected to its opener. `popup.page.popupFeatures` holds the origin and
size the page asked for, and `popup.page.opener` is the opening page.
Without `onPopup`, Chromium shows the popup in a window of its own design
with a location bar. When an attachment prepares the opener before its
first document, as a passkey controller does, the popup is a page
CefKit created, not connected to the opener's page; see
[Attachments](#attachments).

```swift
window.onPopup = { [weak window] popup in
    guard let panel = popup.window, let parent = window?.window else { return popup.show() }
    if let size = popup.page.popupFeatures?.size, size.width > 0, size.height > 0 {
        panel.setContentSize(size)
    }
    panel.tabbingMode = .disallowed
    parent.addChildWindow(panel, ordered: .above)   // layered over its opener
    popup.show()
}
```

A popup closes when its page calls `window.close()`. It stays open when its
opener closes unless you close it, for example from the opener's `onClose`.

### Chrome commands

`page.execute(_:)` runs one of Chrome's own commands (`CefChromeCommand`):
`.find`, `.print`, `.showHistory`, `.showDownloads`, `.showSettings`,
`.createQRCode`, `.zoomIn`, `.bookmarkThisTab`, `.showDevTools` and more.
`canExecute(_:)` says whether one is available. Chrome-style pages
only. `zoomLevel` follows `.zoomIn`, `.zoomOut` and `.resetZoom`, whether you
run them or the user chooses them in Chrome's UI.

Before Chrome runs a command chosen from its menus or keyboard shortcuts, it
calls the delegate's `page(_:handleChromeCommand:disposition:)`. Return
`true` to handle the command yourself, for example `.newTab` or
`.focusLocation`.

`configuration.chromeToolbar` trims Chrome's own UI in Chrome-style windows:
`hiddenAppMenuCommands`, `disabledAppMenuCommands`, `showsToolbarButtons`
and `showsPageActionIcons`.

### Chromium's own interface

Chromium shows some of its interface over a `CefWindow` in windows
of its own: bubbles such as the QR code generator and Cast, the HTTP
sign-in dialog, the find bar, the status bubble with a hovered link's
address. Without Chrome's toolbar, Chromium hangs the toolbar's bubbles
from the top right of the page. That is all CefKit does with them.

The optional `CefChromium` library
(`.product(name: "CefChromium", package: "CefSwift")`) lets the app take
them over. They are surfaces, `CefChromiumSurface`, of a `Kind`, and
`window.chromiumSurfacePolicy` decides, per kind, how each is presented:

| Presentation | Effect |
|---|---|
| `.native` (default) | Chromium draws it, under its anchor if it has one. |
| `.custom` | Chromium's is kept off screen; your interface shows instead. |
| `.hidden` | Nothing shows; a dialog that asks something is cancelled. |

Anchors put Chromium's surfaces under your controls:

```swift
import CefChromium

window.chromiumSurfacePolicy.anchor = .view(addressField, alignment: .trailing)  // every toolbar surface
window.chromiumSurfacePolicy.anchors[.qrCode] = .view(qrButton, alignment: .trailing)
window.chromiumSurfacePolicy[.statusBubble] = .hidden
```

CefChromium recognizes surfaces by overriding methods of Chromium's
private AppKit classes (`CefNSWindow`, `NativeWidgetMacNSWindow`) and by
the class names Chromium's views report through accessibility, so it is
bound to the pinned CEF; SelfTest fails when an update renames them. It
starts following surfaces, in every `CefWindow`, the first time the app
uses any of its window API (`chromiumSurfacePolicy`, `configuration.chromiumSurfacePolicy`,
`chromiumSurfaces`, `setCustomPresentation(for:_:)`, `setStatusBubble(_:)`,
`chromiumSurfaceAnchor(_:alignment:)`, …); surfaces already on screen then
are taken up as they are. Set `chromiumSurfacePolicy` before showing the window, so
nothing shows before it applies. Until then Chromium's interface shows as
it does without the library.

A status bubble or zoom bubble hidden or custom in the window's configuration is
switched off in Chromium when the page is created
(`cef_browser_settings_t`'s `chrome_status_bubble` and
`chrome_zoom_bubble`), so Chromium never creates its window, and
`page.statusText` still follows the pointer. Hidden later, through
`window.chromiumSurfacePolicy`, Chromium's window is created and kept invisible:

```swift
import CefChromium

var configuration = CefWindow.Configuration()
var policy = CefChromiumSurface.Policy()
policy[.statusBubble] = .hidden
configuration.chromiumSurfacePolicy = policy              // window.chromiumSurfacePolicy starts as this
let window = CefWindow(page: page, configuration: configuration)
```

In SwiftUI, mark the views in your toolbar:

```swift
AddressField(page: page)
    .chromiumSurfaceAnchor(alignment: .trailing)
Button("QR Code", systemImage: "qrcode") { page.execute(.createQRCode) }
    .chromiumSurfaceAnchor([.qrCode])
```

- `CefChromiumSurface.Anchor` is `.view(_:alignment:spacing:)` or
  `.rect(_:alignment:spacing:)`, a rectangle in window coordinates. The
  surface hangs below it, `spacing` points away, lined up with its leading
  or trailing edge or centered, and kept inside the window. Surfaces follow
  their anchor as the window moves or resizes, and when Chromium lays them
  out again.
- `anchor` applies to the kinds that hang from Chrome's toolbar
  (`kind.hangsFromToolbar`). The find bar and the sign-in dialog belong to
  the page and move only with an anchor of their own in `anchors`.
  Untitled widgets attached to the page, such as autofill suggestions,
  never move.

Your own interface replaces a kind with `setCustomPresentation(for:_:)`.
The presenter receives the surface whenever Chromium would show it: from
its command (`.find`, `.createQRCode`, `.castMedia`, `.showSharingHub`),
its keyboard shortcut or menu item, or anything else, in which case
Chromium's window is hidden before it is seen. In SwiftUI:

```swift
window.setFindBar { session in FindBar(session: session) }      // under the toolbar, as in Safari
window.setStatusBubble { text in StatusBubble(text: text) }      // over the page, as its pageOverlay
window.setCustomPresentation(for: .qrCode) { surface in         // in a panel at the kind's anchor
    QRCodeView(url: surface.url).frame(width: 200, height: 200).padding()
}
```

`FindBar`, `StatusBubble` and `QRCodeView` are views of your own; the
Browser example has all three (`QRCodeView` draws the code with Core
Image's `CIFilter.qrCodeGenerator()`).

A surface carries what a replacement needs: `kind`, `title`, `page`,
`url` (the address a QR code encodes, or the page's), `anchorRect`,
`position(_:)` to place a window of yours as Chromium would, and
`dismiss()`. A panel from the SwiftUI method closes on Esc, on a click
elsewhere, and when the surface is dismissed, and gives keyboard focus
back to the window. `presentationForChromiumSurface` decides per surface
as it appears, `chromiumSurfaces` lists those presented, and
`onChromiumSurface` hears about every one, whatever its presentation:
custom ones without a presenter, hidden ones (already dismissed), and
those CefChromium has no kind for, as `.other(identifier)`, so that new
Chromium interface is never invisible to the app.

A surface's `state` is `.presented` until it turns `.dismissed(_:)`, once,
with the reason:

| Dismissal | When |
|---|---|
| `.app` | `dismiss()`; for a custom find bar, also `findSession.end()`. |
| `.chromium` | Chromium ended it: Esc, a click outside or a button of its bubble, the page navigating to another document (custom surfaces follow Chromium's bubbles here), the status text going away. |
| `.replaced` | A newer surface of the kind took its place: a second ⌘D, QR code or zoom command while a custom one is open. ⌘F with a custom find bar open keeps the bar and its search instead. |
| `.presentation` | The kind's presentation changed while it was open (native → hidden or custom, custom → native), or it was hidden as it appeared. |
| `.window` | The window, and with it the page, closed. Nothing is announced afterwards. |

Changing `chromiumSurfacePolicy` applies at once: Chromium's surface of a
kind turned `.custom` is hidden and handed to your presenter with the same
`url`; your interface for a kind turned `.native` is dismissed, and
Chromium shows the next one. Native surfaces follow their anchor as the
window moves, resizes, enters full screen or changes screen, and as an
anchor view moves within the window; `.leading` and `.trailing` follow the
window's layout direction.

What CefChromium can do differs by kind, and `kind.capabilities` says it:
every kind is observed (announced, listed, dismissed with a reason);
`.anchor` moves Chromium's surface, `.hide` keeps it off screen (cancelling
what it asks), `.dismiss` closes it on request, and `.replace` lets your
interface take its place, which only makes sense where the app can get
what the surface shows and do what it offers. `setCustomPresentation(for:_:)`
does nothing for a kind without `.replace`, and a `.custom` or `.hidden`
presentation a kind does not allow stays native.

| Surface | Kind | Anchor | Hide | Dismiss | Replace: what your interface uses |
|---|---|---|---|---|---|
| Find bar | `.findBar` | Yes (own anchor) | Yes | Yes | `page.findSession`: `text`, `isCaseSensitive`, `matchCount`, `activeMatch`, `next()`, `previous()`, `end()`; ⌘G and ⇧⌘G move through the matches. |
| QR code | `.qrCode` | Yes | Yes | Yes | `url`, to encode with Core Image's `CIFilter.qrCodeGenerator()`. |
| Cast | `.cast` | Yes | Yes | Yes | `url`; the profile's `mediaRouter` (each profile has its own) lists `sinks` and `routes` and casts Cast apps and presentation URLs. Mirroring a tab needs Chromium's dialog. |
| Share | `.share` | Yes | Yes | Yes | `url`, `title`. Chromium's share menu needs its toolbar, so by default the command opens macOS's share menu at the anchor. |
| Zoom bubble | `.zoom` | Yes | Yes | Yes | `page.zoomLevel` (Chromium scales by 1.2 to its power). The zoom commands still zoom; hidden, only the bubble goes. |
| Bookmark added (⌘D) | `.bookmark` | Yes | Yes | Yes | `url`, `title`; `CefBookmarks` adds, edits and removes the bookmark. |
| Page info | `.pageInfo` | Yes | Yes | Yes | `page.connectionSecurity` and the profile's `siteSettings`. |
| Downloads | `.downloads` | Yes | Yes | Yes | `page.downloads` and the delegate's download decisions. |
| Status bubble | `.statusBubble` | No | Yes | No | `page.statusText`: `.custom` presents a surface while it is not empty; `setStatusBubble(_:)` draws it over the page. |
| Fullscreen notice | `.fullscreenNotice` | Yes | Yes | No | `page.isFullscreen`. Also shown for keyboard and pointer lock. |
| HTTP sign-in | `.signIn` | Yes (own anchor) | Yes | Yes | None in Chromium's dialog: with the default `authenticationPrompt = .delegate`, `page(_:credentialFor:)` answers instead and no dialog shows. Hidden or dismissed, the sign-in is cancelled. |
| Permission prompt | `.permissionPrompt` | Yes | Yes | Yes | Never shown in CefSwift: every request (camera, microphone, location, notifications, clipboard, MIDI, window management, protocol handlers, multiple downloads, screen capture) goes to `page(_:decidePermissionFor:)`, so there is no prompt, quiet chip or indicator to hide. |
| Translate | `.translate` | Yes | Yes | Yes | None: CEF has no translation API. |
| Save password | `.savePassword` | Yes | Yes | Yes | None: CEF exposes no password store. |
| Device chooser (USB, serial, HID, Bluetooth) | `.deviceChooser` | Yes | Yes | Yes | None: CEF has no device chooser API. Hidden or dismissed, the page's request fails. |
| Autofill suggestions | `.autofillSuggestions` | No | Yes | No | None: CEF exposes no autofill data. Placed by Chromium at the field. |
| Payment sheet | `.paymentRequest` | No | Yes | Yes | None. |
| Print preview | `.printPreview` | No | Yes | Yes | None; `page.printToPDF` prints without it. Hidden or dismissed, printing is cancelled and the page takes input again. |
| Anything else | `.other(title)`, `.other("view:Class")` | Titled ones | Yes | Titled ones | None. Identifiers are Chromium's and change between versions. |

CEF 156 shows the bookmark, translate, page info and save-password
bubbles neither without Chrome's toolbar nor with it in a `CefWindow`, as
SelfTest's surface inventory found; CefChromium recognizes them should a
later CEF show them. `IDC_MANAGE_PASSWORDS_FOR_PAGE` does nothing in
CefKit: in CEF 156 it ends the browser process.

Other interface Chromium shows lives elsewhere: JavaScript dialogs, the
`beforeunload` question, file choosers, HTTP authentication answers,
client certificates and certificate errors go through the
[delegate](#decisions); context menus through CefKit's
[context menu](#context-menu); tooltips, `<select>` menus, date
pickers and the color panel are AppKit or page popups Chromium places at
the page element; picture in picture, the task manager and DevTools are
windows of their own, not attached to the `CefWindow`; crash pages and Safe
Browsing warnings are pages.
### Tabs Chromium opens itself

Chromium opens some pages in tabbed windows of its own design, with
Chrome's tab strip and toolbar:

| Path | Opener | Disposition |
|------|--------|-------------|
| A link from `chrome://settings`, such as Autofill and passwords → Passkeys | none | `.unknown` |
| Chrome commands such as `.newTab` and `.newWindow` that the delegate does not handle | none | `.unknown` |
| Tabs restored from an earlier session | none | `.unknown` |
| A ⌘-click (`.newBackgroundTab`) or ⇧-click (`.newWindow`) in a Chrome-style page whose delegate answers `.allowNativePopup` | the clicked page's document | as clicked |

`CefRuntime.shared.onChromeTab` decides what happens to each. The request
carries the page Chromium created (live, and in `CefRuntime.shared.pages`),
the URL it opens, its `CefProfile` (`nil` for one Chromium made itself,
such as its own incognito profile), the page that asked for it,
and the disposition. Open the URL in your own UI and answer `.close`, or
answer `.showInChromeWindow`:

```swift
CefRuntime.shared.onChromeTab = { request in
    // Your tab UI; open it in request.profile, next to request.opener.
    openTab(request.url, inBackground: request.disposition == .newBackgroundTab)
    return .close
}
```

Chromium's window, the one holding that page's view, stays off screen
until the handler answers; other windows are left alone, and so is a
Chromium window already on screen that the tab joined. `.close` closes
the page, and its window when that window shows no other tab;
`.showInChromeWindow` shows the window and announces the page through
`onPageCreated`. CEF cannot move a page out of Chromium's tab strip,
so the tab you open is a new page that starts from the URL: it has no
back-forward list, and a form submission opened in a new tab loads again
as a plain request. When `onChromeTab` is `nil`, Chromium shows these
pages itself. Leave it `nil` in apps that use `openChromeWindow`, whose
new tabs Chromium opens the same way.

Popups and links with `target=_blank` from a `CefWindow` open in a
browser view of their own, which `CefWindow.onPopup` adopts with
its opener and history intact; they never reach `onChromeTab`.

Every other browser Chromium creates on its own, popups and DevTools
included, is passed to `CefRuntime.shared.onPageCreated`. Assign a
delegate there to manage it. Pages that `onChromeTab` closes do not
reach `onPageCreated`. `CefRuntime.shared.pages` lists every live
page.

## Customizing Chromium's own pages

Chrome-style pages show Chromium's internal pages, such as
`chrome://settings`, `chrome://history` and `chrome://downloads`. You can
rename, restyle and replace them.

**Names.** `productName` replaces "Chromium" in settings, `chrome://version`,
dialogs and the About page. `stringOverrides` replaces any other built-in
string by its `IDS_*` identifier, as a `CefRuntime.StringID`. The named constants are
`.productName`, `.shortProductName` and `.companyName`; other identifiers are
in the vendored `cef_pack_strings.h` and can change between CEF versions.

```swift
configuration.productName = "Orbit"
configuration.stringOverrides[.companyName] = "Orbit Software"
```

**Scripts and styles.** User scripts also run on `chrome://` pages; scope
them with a URL pattern:

```swift
pageConfiguration.userScripts = [
    .styleSheet("#about-menu { display: none !important }", matching: ["chrome://settings/*"]),
]
```

Internal pages are built from web components whose markup sits in shadow
roots. `styleSheet(_:matching:includingShadowRoots:)` reaches into them, but
a selector cannot cross a shadow boundary: write `#themeRow`, not
`settings-appearance-page #themeRow`, because the row lives in that
component's shadow root. Matching rows by the preference they edit
(`settings-toggle-button[pref-key="browser.show_home_button"]`) holds up
across Chromium updates better than matching by position. Scripts run
on `chrome://` pages as on any other, before the page's own scripts.

**Replacing a page.** Cancel the navigation and load a page of your own,
served from a [custom scheme](#serving-your-own-content):

```swift
func page(_ page: CefPage, decidePolicyFor navigation: CefNavigationAction) -> CefNavigationDecision {
    guard navigation.url?.absoluteString.hasPrefix("chrome://settings/help") == true else { return .allow }
    page.load(URL(string: "orbit://about/")!)
    return .cancel
}
```

The Browser example replaces Chromium's About page this way and trims
`chrome://settings` with a style sheet
(`Examples/Sources/Browser/Features/ChromiumPages/ChromiumPages.swift`).

## Profiles

A `CefProfile` holds cookies, storage, cache, preferences, extensions and
theme. Pages that share a profile share all of it.

| Profile | Storage |
|---|---|
| `CefProfile.default` | `<root>/Default`, Chromium's own profile, loaded as Chromium starts; used when `CefPage.Configuration.profile` is `nil`. |
| `CefProfile.persistent(id:displayName:)` | `<root>/Profile-<id>`, with characters other than lowercase letters, digits, `-` and `_` percent-encoded. The same identifier returns the same profile. |
| `CefProfile.incognito()` | In memory only; discarded with the profile. Its `isIncognito` is true. |

`<root>` is `CefRuntime.Configuration.rootCacheDirectory`, by default
`~/Library/Application Support/<bundle ID>/CefSwift`. `profile.storageDirectory`
is where a loaded profile keeps its files, as its request context reports
it (`get_cache_path`); `nil` for an incognito profile.

```swift
let profile = CefProfile.persistent(id: "work", displayName: "Work")
try await profile.ready()                        // loaded by Chromium, from its directory
try profile.preferences.set(false, for: .savesPasswords)
let fontSize = profile.preferences[.defaultFontSize]
profile.setColorScheme(.dark, accentColor: .systemIndigo)

let cookies = try await profile.cookies(for: url)   // [CefProfile.Cookie]
try await profile.setCookie(CefProfile.Cookie(name: "theme", value: "dark", domain: "example.com", sameSite: .lax))
try await profile.deleteCookies(for: url, named: "session")
```

A profile's `id` is its identity and names its storage in both engines;
`displayName` is what to show, and can change without moving anything.
Store `id` to find the profile again. Identifiers map to directory names
one to one, also on a case-insensitive volume, so `"a/b"`, `"a_b"`,
`"Work"` and `"work"` are four profiles, and no name is one Chromium uses
in `<root>` itself (`Default`, `Local State`, `Profile 1`). CefChromium's
`bookmarks`, `history` and `autocomplete` hold their profile, so
`CefProfile.incognito().autocomplete` keeps its profile alive while you
use it; the profile does not hold them back, so neither keeps the other
alive forever.

A `CefProfile.Cookie` carries everything CEF stores: `name`, `value`,
`domain` (a leading dot for a domain cookie), `path`, `isSecure`,
`isHTTPOnly`, `expirationDate` (nil for a session cookie), `sameSite`,
`priority`, and Chromium's `creationDate` and `lastAccessDate`. CEF 158
reports no partition key, so a partitioned (CHIPS) cookie is listed
without the site it is keyed to. Every cookie call returns once Chromium
has finished:

| Call | Returns |
|---|---|
| `cookies(for:)` | The cookies a request to the URL carries, HTTP-only included; all of them with `nil`. |
| `enumerateCookies(for:using:)` | Hands them over one at a time, on the main actor, until the closure sets `stop`. |
| `setCookie(_:for:)` | Nothing; throws `CefError.operationFailed` when Chromium refuses the cookie (a domain that does not match the URL, characters a cookie cannot hold, `SameSite=None` without `isSecure`). Without a URL, the cookie's domain and path make one. |
| `deleteCookies(for:named:)` | How many Chromium deleted: the named one, every host cookie of the URL, or with both `nil` every cookie. |
| `deleteCookies(for:where:)` | How many the predicate picked. |
| `flushCookies()` | Nothing, once the store is on disk. |

A cancelled task stops waiting at once and throws `CancellationError`;
Chromium finishes what it had started, and its answer is dropped. The
same holds for the network maintenance calls below, `resolveHost(_:)`,
`printToPDF(at:configuration:)`, `cast(_:to:)` (a route Chromium creates
after the caller stopped waiting is ended) and
`CefRuntime.shared.installWidevine()`.

`preferences.allValues(includingDefaults:)` returns every preference as one JSON
object. `setColorScheme(_:accentColor:)` themes Chrome-style UI and sets the
`prefers-color-scheme` pages see.

### What is configured where

A profile holds the defaults for every page in it: pages the app creates
and pages Chromium creates itself (native popups, tabs and windows opened
from Chrome's UI, extension pages). A page adds to them or overrides them
where CEF lets it. The runtime keeps what is process-wide, and what every
profile starts from.

| Concern | Runtime (`CefRuntime`, its `Configuration`) | Profile (`CefProfile`) | Page (`CefPage.Configuration`, its delegate) |
|---|---|---|---|
| Scheme handlers | `registerSchemeHandler(scheme:domain:handler:)`: every profile, present and future | `registerSchemeHandler(scheme:domain:handler:)`: this profile, in place of the runtime's | — |
| Request filter | — | `requestFilter`: its pages' requests and their workers' | `requestFilter`: the page's own requests, instead of the profile's |
| Permissions | — | `delegate`'s `profile(_:decidePermissionFor:in:)`; `siteSettings` answer first | delegate's `page(_:decidePermissionFor:)`, instead of the profile's |
| Downloads | — | `downloadPolicy`, `delegate`'s `profile(_:decideDestinationFor:)`, `downloads` | `downloads` (the page's share of the profile's) |
| User scripts | — | `userScripts` | `userScripts`, after the profile's; `addUserScript(_:)`, `removeUserScript(_:)` |
| Bridges | — | `bridges` | `bridges`; one of the same name replaces the profile's |
| Attachments | — | `attachments` | `attachments`, after the profile's |
| Chromium settings | `profiles`: what every profile starts from; `network.secureDNS`, `privacy.hyperlinkAuditing`, `services`, switches and features: process-wide | `configuration`: third-party cookies, HTTPS-First, passwords, autofill, translation, preloading, proxy | `content`: JavaScript, images, WebGL, storage, clipboard, fonts, encoding |
| Preferences by name | `preferences` (every profile, and the app's own) | `preferences` | — |

Precedence is page, then profile, then runtime, and nothing is set in two
places with different meanings. A page's popups, and the tabs Chromium
opens inside a CefKit window, take the configuration of the page that
opened them; a page in a window Chromium opens by itself has the default
configuration, so the profile's policy is all it gets. CefKit's hidden
service pages get none of a profile's page policy.

### Request filter

`profile.requestFilter` sees the network requests of every page of the
profile and of their service and shared workers, and returns `.allow`,
`.block`, `.redirect(_:)`, `.setHeaders(_:)`, `.restrictCookies(to:)` or
`.rewriteResponse(_:)`.
A page with a `requestFilter` of its own uses that one for its own
requests instead. The app's own requests ([Requests through Chromium's
network stack](#requests-through-chromiums-network-stack)) are not
filtered: CEF does not hand them to a profile's handlers.

```swift
profile.requestFilter = CefRequestFilter(
    hosts: ["ads.example", "tracker.example"], resourceTypes: [.script, .image, .fetch]
) { request in
    request.isThirdParty ? .block : .allow
}
```

`hosts` (each with its subdomains), `urlPatterns` (`*` for any run of
characters) and `resourceTypes` say which requests the filter wants. They
are tested in C, on Chromium's IO thread, on the address as Chromium hands
it over, as each request starts: a request outside them costs no Swift
value and never reaches the closure. A filter with none of them wants
every request.

A `CefResourceRequest` has the `url`, `method`, `resourceType` (`.mainFrame`,
`.subframe`, `.script`, `.image`, `.fetch`, `.serviceWorker`, …),
`isNavigation`, the requesting `frame` (`nil` for a worker's request), the
`pageIdentifier`, the `referrer`, the `initiator` (the origin of the
document that started it), `firstPartyURL` (the site of the top-level
document, for cookies) and `isThirdParty`. `isThirdParty` compares the
request's site with its first party's by registrable domain, the last two
labels of a host or three under a two-letter country code with a short
second label (`example.co.uk`); it has no public suffix list.

`.restrictCookies(to: [])` sends the request without the profile's cookies
and saves none its response sets (`get_cookie_access_filter`); `.save` or
`.send` lets one direction through.

`.rewriteResponse(_:)` rewrites the body of the request's response. Its
`CefResponseRewriter` sees the response's status and headers once they
arrive and returns the rewrite for the body, or `nil` to let the response
through untouched:

```swift
profile.requestFilter = CefRequestFilter(hosts: ["example.com"], resourceTypes: [.mainFrame]) { _ in
    .rewriteResponse(CefResponseRewriter { response in
        guard response.mimeType == "text/html" else { return nil }
        return { body in
            Data(String(decoding: body, as: UTF8.self)
                .replacingOccurrences(of: "</head>", with: "<style>.ad { display: none }</style></head>").utf8)
        }
    })
}
```

The rewrite gets the whole body once its last byte has arrived, after
Chromium has undone its `Content-Encoding`; the page receives nothing of
the response until then. A body longer than `maximumLength` (16 MB by
default) is not rewritten and passes through as it arrives. A rewritten
body may be shorter or longer than the original: Chromium does not hold
it to the response's `Content-Length`. Both closures run on the IO
thread, like `decide`.

The status and headers cannot change: CEF filters a response's body as it
streams, but hands the response's headers to the embedder read-only
(`get_resource_response_filter`, `on_resource_response`). The
[design notes](design-notes.md#rewriting-response-bodies) cover the route
around that, which CefKit does not take, and what a rewrite costs.

Chromium waits for the answer on its IO thread, so the closure runs
there, isolated to `CefIOActor`, and must be fast. State it keeps on
`CefIOActor` needs no lock; state on the main actor it cannot read. Keep a
copy on `CefIOActor` and update it from the main actor:

```swift
@CefIOActor var blockedHosts: Set<String> = []

profile.requestFilter = CefRequestFilter { @CefIOActor request in
    blockedHosts.contains(request.url?.host() ?? "") ? .block : .allow
}

// When the user edits the list, on the main actor:
let hosts = Set(settings.blockedHosts)
Task { @CefIOActor in blockedHosts = hosts }
```

### Profile settings

`profile.configuration` holds the Chromium settings a profile applies to
itself. It starts as `CefRuntime.Configuration.profiles`, and changing any
of it overrides it for that profile alone, at once or as Chromium loads
the profile; setting an option back to `.automatic` resets its
preference. An incognito profile that blocks third-party cookies and
saves no passwords, and one that goes through a proxy:

```swift
let incognito = CefProfile.incognito()
incognito.configuration.privacy.thirdPartyCookies = .block
incognito.configuration.credentials.passwordSaving = .disabled

let work = CefProfile.persistent(id: "work")
work.configuration.network.proxy = .servers("proxy.example:8080", bypassing: ["*.internal", "<local>"])
// .automatic, .system, .direct, .servers(_:bypassing:), .autoConfiguration(URL)
```

The proxy is the profile's `proxy` preference, which Chromium applies to
its request context as it changes. A `--proxy-server` switch on the
command line wins over it for the whole app.

### Loading a persistent profile

Chromium loads a persistent profile in the background the first time
anything uses it in a launch, and creates its directory the first time
ever; the default and incognito profiles are ready at once. What waits,
and what does not:

| Called while the profile loads | What happens |
|---|---|
| Pages, in every host (`CefWebView`, the AppKit views, `CefWindow`, `openChromeWindow`) and their popups | Wait, and are created once it is loaded. The page stays `.pending`, and `load(_:)`, `ready()` and `waitUntilLoaded(timeout:)` work as for any page being created. A `CefWindow` opens at once and gets its page when the page comes. A view given another browser, or none, meanwhile does not get this one later. Quitting closes the pages still waiting: their `ready()` throws `CefError.pageClosed`, and the profile's `ready()` throws `CefError.shutDown`. |
| `cookies(for:)`, `enumerateCookies(for:using:)`, `setCookie(_:for:)`, the `deleteCookies` calls, `flushCookies()` | Chromium queues them until the profile is loaded. |
| `data(for:)`, `bytes(for:)`, `download(for:to:)`, `resolveHost(_:)`, the `clear…` calls | Wait for the profile. |
| `siteSettings.set(…)`, `setDefaultSetting(_:for:)`, `setColorScheme(_:accentColor:)` | Apply once it is loaded. |
| `preferences`, and `siteSettings` reads | Have nothing yet: reads return `nil` or `.default`, and `preferences.set` throws. Await `profile.ready()` first. |

If Chromium cannot load the profile from its directory, nothing falls
back to memory: its pages close as they are created, `ready()` (the
profile's and each page's) throws `CefError.profileUnavailable(reason)`,
its requests throw the same, and CefKit logs the reason. Something in
the way of the directory, a file of the same name, is one cause.

The rule behind the layout, from CEF's `cef_types.h` and as Chromium 156
applies it: `root_cache_path` is Chromium's user data directory, and a
request context's `cache_path` must be a direct child of it. Chromium's
profile manager creates profiles nowhere else; for any other path, a
nested one such as `<root>/Profiles/<id>` included, it logs “Cannot create
profile at path” and gives the context a new in-memory profile, and CEF
still reports the context initialized. Chromium compares the paths with
symbolic links resolved, so a profile path through a link (`/var` for
`/private/var`, where `FileManager.temporaryDirectory` points) is refused
too; CefKit resolves the root before it builds profile paths. The
global `cache_path` is always the root itself: Chromium ignores a child
there and uses `Default`.

Earlier CefSwift builds put persistent profiles at `<root>/Profiles/<id>`.
Chromium refused that path, so those profiles were in memory and nothing
of theirs was saved: what is left there is empty directories, which you
can delete. Nothing is migrated.

CefKit has no call that deletes a profile's data from disk. Chromium
keeps a profile it has loaded open until it shuts down, so remove a
profile's directory only while the app is not running, for instance
early at the next launch, before `CefRuntime.initialize`.

### Network maintenance

A profile clears what Chromium keeps for its connections, each `async`
and done when it returns; each throws only `CancellationError`:

```swift
try await profile.clearHTTPCache()                   // cookies and site data stay
try await profile.clearCertificateExceptions()       // certificate errors the user accepted
try await profile.clearHTTPAuthenticationCredentials()
try await profile.closeAllConnections()
let addresses = try await profile.resolveHost("example.com")   // ["93.184.215.14", …]
```

Clearing certificate exceptions does not close a connection that uses
one; close all connections too, or the page keeps going without
asking. `resolveHost(_:)` uses the profile's DNS settings, Secure DNS
included, and throws when the name does not resolve.

### Clearing a site's data

`clearSiteData(for:types:)` deletes what one site keeps in the profile:
its cookies, `localStorage`, IndexedDB, Cache Storage, service workers,
file systems, Shared Storage and Storage Buckets, or the
`CefProfile.SiteDataTypes` asked for. Other sites keep theirs, and the
HTTP cache, which Chromium does not keep per site, stays.

```swift
// "Forget this site"
try await profile.clearSiteData(for: URL(string: "https://example.com")!)
// Sign out of it, keeping its offline data
try await profile.clearSiteData(for: URL(string: "https://example.com")!, types: [.cookies, .localStorage])
```

Only the address's scheme, host and port count. CEF has no call for this,
so it runs the DevTools Protocol's `Storage.clearDataForOrigin` in one
of the profile's live pages, whose `devTools` session attaches with no
domain enabled (see [Features that use the DevTools
Protocol](#features-that-use-the-devtools-protocol)); a discarded page is
not restored for it, and a profile with no live page throws. Cookies are
deleted for the origin's host: a cookie a parent domain set
(`Domain=example.com`, seen from `www.example.com`) stays, as with
`deleteCookies(for:named:)`. Clearing one site's cookie, `localStorage`,
IndexedDB database and Cache Storage cache took 28 ms (CEF 158.0.6, M2,
2026-11-28).

### Requests through Chromium's network stack

A profile makes the app's own requests the way its pages make theirs:
with its cookies (sent, and stored from the response), HTTP cache, proxy
settings, client certificates, Secure DNS and `Accept-Language`, and
answered by your scheme handlers. `URLSession` shares none of that with
Chromium, so a request made with it is signed out of the sites the user
signed in to in a page.

```swift
var request = URLRequest(url: URL(string: "https://intranet.example/api/me")!)
request.setValue("application/json", forHTTPHeaderField: "Accept")
let (data, response) = try await profile.data(for: request)
if response.statusCode == 200 { print(String(decoding: data, as: UTF8.self)) }

// The body as it arrives, then into a file.
let (body, head) = try await profile.bytes(for: URLRequest(url: url))
for try await chunk in body { print(head.statusCode, chunk.count) }
let saved = FileManager.default.temporaryDirectory.appending(path: "report.pdf")
_ = try await profile.download(for: URLRequest(url: url), to: saved)
```

The `URLRequest` says what it can: method, headers, `httpBody`,
`cachePolicy`, `timeoutInterval` (the longest wait for the next part of
the response), `httpShouldHandleCookies` (cookies and stored HTTP
credentials), and a `Referer` header, which becomes the referrer.
`RequestConfiguration` holds the rest:

```swift
var requestConfiguration = CefProfile.RequestConfiguration()
requestConfiguration.stopsAtRedirects = true            // a 3xx is the response
requestConfiguration.credential = { challenge in        // HTTP or proxy authentication
    challenge.host == "intranet.example" ? CefCredential(username: "ada", password: "…") : nil
}
requestConfiguration.uploadProgress = { progress in print(progress.fractionCompleted ?? 0) }   // on the IO thread
let (_, redirect) = try await profile.data(for: URLRequest(url: url), configuration: requestConfiguration)
print(redirect.value(forHTTPHeaderField: "Location") ?? "")
```

As with `URLSession`, an HTTP error status is a response. A request that
fails throws a `CefLoadError` with Chromium's network error (`code`
`-105`, `message` `net::ERR_NAME_NOT_RESOLVED`); its `urlError` is the
closest `URLError`. Cancelling the task cancels the request and throws
`CancellationError`; so does leaving a `bytes(for:)` loop early or
dropping its body. Without a `credential` closure a challenge is not
answered, and its 401 or 407 is the response. A request body is bytes
or a file (`bodyFile`, which Chromium reads itself): an
`httpBodyStream` cannot be sent.

Chromium hands a streamed body over as it reads it and cannot be paused.
A body from `bytes(for:)` keeps up to `streamMemoryLimit` bytes (16 MB)
the loop has not read in memory, and by default puts the rest in a
temporary file that the loop reads next, so a slow loop, even one on a
busy main actor, still gets every byte in order, then the end or the
request's error. The file is made in the profile's directory, or for an
incognito profile in the temporary directory; it is unlinked as soon as
it is opened, so a crash leaves nothing named on disk, and closed when
the body ends, is cancelled, or the app quits. `streamOverflow` chooses:

```swift
var streaming = CefProfile.RequestConfiguration()
streaming.streamOverflow = .spillToDisk(limit: 512 << 20)   // at most 512 MB waiting on disk
streaming.streamOverflow = .fail                            // never on disk: falling 16 MB behind fails
let (feed, _) = try await profile.bytes(for: URLRequest(url: url), configuration: streaming)
for try await chunk in feed { print(chunk.count) }
```

Past either limit the request fails with `ERR_INSUFFICIENT_RESOURCES`,
after the loop has read what arrived before. Chunks on their way to the
file are in memory until the disk takes them, which matters only when
the network is faster than the disk, as a local server can be. Use `.fail` for a body
that must not touch disk, such as sensitive data in an incognito
profile. `download(for:to:)` writes each chunk straight into its file
and never falls behind. `data(for:)` copies each chunk once, into a
`Data` sized from `Content-Length`.

Redirects are followed or, with `stopsAtRedirects`, returned; Chromium
does not report the ones it follows. Requests are the profile's, not a
page's: CEF can tie one to a frame (`cef_frame_t.create_urlrequest`),
which only routes it through that page's request filter and
authentication delegate, so CefSwift does not offer it.

### Site settings

`profile.siteSettings` holds what each site may use, as Chrome's site
settings do: a `CefSitePermission` (`.camera`, `.microphone`,
`.geolocation`, `.notifications`, `.popups`, `.javaScript`, `.images`,
`.cookies`, `.sound`, `.automaticDownloads`, `.clipboard`, `.usbDevices`,
`.serialPorts`, `.hidDevices`, `.bluetoothDevices`, …) set to `.allow`,
`.block` or `.ask` for an origin:

```swift
let site = URL(string: "https://meet.example")!
let settings = profile.siteSettings
settings.set(.allow, for: .camera, origin: site)
settings.setting(for: .notifications, origin: site)      // .ask: the default applies
settings.setDefaultSetting(.block, for: .popups)         // for every site without its own
settings.reset(origin: site)                             // the defaults apply again

for await change in settings.changes {
    print(change.permission, change.origin)
}
```

`setting(for:origin:)` returns the value that applies: the site's own or
the profile's default. `supportedSettings` lists the values a permission
takes; Chromium has no `.ask` for content switches such as images and
JavaScript, and no `.allow` for device choosers, which ask for each
device. Cookies also take `.sessionOnly`. Settings belong to origins, so
every page of a site shares them.

`changes` reports every change for as long as you iterate it, including
those Chromium's own prompts and `chrome://settings` make.
`exceptions(for:)` lists the values sites have of their own. Chromium has
no call for that; it reads the profile's
`profile.content_settings.exceptions` preference, where Chromium keeps
them, so for an incognito profile, which keeps them in memory, it lists
none.

The settings are the "check" side of permissions: what Chromium consults
without asking anyone. The settings and the permission delegates
([Permissions](#permissions)) agree. Chromium does not ask
about a prompt-based permission (notifications, location, MIDI, window
management, …) that a site has `.allow` or `.block` for, and keeps the
answer the delegate gives, `.allow` or `.deny`, for the site as Chrome
does. Camera and microphone requests reach the delegate before Chromium
reads the settings, so CefSwift answers them from the settings itself, and
asks the delegate only about kinds that are still `.ask`. An answer there
applies to that request; `.alwaysAllow` and `.alwaysDeny` also store it.
Screen and system-audio capture (`.screenCapture`, `.systemAudioCapture`)
are kinds of their own, never answered by the camera's or microphone's
settings and never stored: granting one hands the page the screen without
Chromium's picker, so the delegate is asked on every request. Camera
movement (`.cameraPanTiltZoom`) is separate from `.camera` too, stored as
`CefSitePermission.cameraPanTiltZoom`:

```swift
func page(_ page: CefPage, decidePermissionFor request: CefPermissionRequest) async -> CefPermissionDecision {
    let (allowed, remember) = await askUserRemembering(about: request.kinds, from: request.origin.absoluteString)
    switch (allowed, remember) {
    case (true, true): return .alwaysAllow
    case (true, false): return .allow
    case (false, true): return .alwaysDeny
    case (false, false): return .deny
    }
}
```

### Bookmarks, history and suggestions

With the optional `CefChromium` library
(`.product(name: "CefChromium", package: "CefSwift")`), a profile gives you
the data behind Chrome's bookmarks, history and address bar:

```swift
import CefChromium

let bookmark = try await profile.bookmarks.add(url, title: "CefSwift")
let roots = try await profile.bookmarks.tree()
let recent = try await profile.bookmarks.recent(limit: 12)
for await _ in profile.bookmarks.changes { /* refresh your UI */ }

let visits = try await profile.history.search("swift", limit: 20)
let topSites = try await profile.history.topSites()
try await profile.history.remove(visits)
for try await page in profile.history.entries(matching: "", pageSize: 200) { print(page.count) }
let icons = try await profile.history.favicons(for: visits.map(\.url))

for try await result in profile.autocomplete.results(for: "cef") {
    print(result.suggestions.map(\.text), result.isComplete)
}
```

- `bookmarks` also has `bookmark(_:)`, `children(of:)`, `search(_:)`,
  `bookmarks(for:)`, `addFolder(_:in:at:)`, `update(_:title:url:)`,
  `move(_:to:at:)` and `remove(_:)`. `changes` yields for edits made through
  this API and in Chrome's UI; edits made while the consumer is busy are
  reported once, as one signal to read again.
- `history` groups visits by day, as `chrome://history` does. It records
  only visits made in Chrome-style pages. `topSites()` includes visits
  made up to the call and takes up to a second.
- `history.entries(matching:pageSize:)` reads the same history a page at
  a time, each page when the loop asks for it, so a long history never
  sits in memory whole.
- `history.favicon(for:size:)` returns the icon Chromium keeps for a page
  that is not open, such as a history entry, bookmark or most-visited site,
  or `nil` when it has none; `favicons(for:size:)` asks for a whole list in
  one call. Icons arrive as their pixels, which become the image's bitmap
  without being encoded on the way. For an open page, use
  `page.favicon`.
- An incognito profile keeps no history: its `history` methods throw. It
  shares the default profile's bookmarks, as Chrome's incognito windows do,
  so `incognito.bookmarks` is `CefProfile.default.bookmarks`.
- `autocomplete.results(for:currentURL:allowsInlineCompletion:)` streams
  what Chrome's address bar would show, ranked, each suggestion with a
  `kind` (history, bookmark, open tab, search, …), `detail` (a page's
  title), `relevance`, `inlineCompletion` and `isBookmarked`. Results come
  as Chromium's providers answer (local matches within a few milliseconds,
  the search engine's when the network answers), and the last one
  `isComplete`. `suggestions(for:)` returns only that last one.
  Search-engine suggestions come from the network; filter on `kind` to keep
  only local results.
- The latest query wins. Starting one ends the profile's query still
  running (its stream finishes, `suggestions(for:)` throws
  `CancellationError`), and Chromium stops working on it, so query on every
  keystroke without debouncing. Ending the consuming task does the same.

Suggestions as you type, in SwiftUI: `.task(id:)` ends the stream for the
text it replaces.

```swift
import CefChromium
import SwiftUI

struct AddressField: View {
    let profile: CefProfile
    @State private var text = ""
    @State private var suggestions: [CefAutocomplete.Suggestion] = []

    var body: some View {
        VStack(alignment: .leading) {
            TextField("Search or enter address", text: $text)
            ForEach(suggestions) { suggestion in
                Text(suggestion.text) + Text(suggestion.inlineCompletion).foregroundStyle(.secondary)
            }
        }
        .task(id: text) {
            do {
                for try await result in profile.autocomplete.results(for: text) {
                    suggestions = result.suggestions
                }
            } catch {
                suggestions = []
            }
        }
    }
}
```

In AppKit, hand the field's text to `results(following:)` as a stream:

```swift
let (texts, typed) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(1))
typed.yield("swi")  // in controlTextDidChange(_:), the field's text
for try await result in profile.autocomplete.results(following: texts) {
    print(result.text, result.suggestions.prefix(8).map(\.text))
}
```

CEF has no API for any of this. CefChromium uses the services Chromium's own
pages use (`chrome.bookmarks`, and the Mojo handlers of the history, new
tab and `chrome://omnibox-internals` pages) from hidden service hosts, one renderer
process each. A host starts on the first call that needs it, in about a
tenth of a second, and closes 30 seconds after its last call, when macOS
runs low on memory, and when its profile's last page closes, which lets
an incognito profile and its data go. Its window stays invisible, even when
Chromium brings its windows forward. While the bookmarks host is closed,
`tree()`, `children(of:)`, `bookmark(_:)` and `recent(limit:)` read
Chromium's `Bookmarks` file, and `changes` watches it, so following
bookmarks costs no process; an edit made in Chrome's own UI reaches them
about 2.5 seconds later, when Chromium saves the file. Chromium does not
save while the app shows no page in a visible window; until it has, and
in a new profile that has no file yet, those reads start the host
([architecture](architecture.md#internal-page-services)).

These interfaces are internal to Chromium and more likely than CefKit to
change with a Chromium update, which is why they live in the optional
`CefChromium` library, bound to the pinned CEF; `chrome://omnibox-internals` is a
debugging page, so `autocomplete` is experimental. SelfTest exercises all
of them, so a CEF update that breaks one fails CI.

A call costs a renderer round trip, about a tenth of a millisecond, plus
Chromium's own work: about 0.5 ms for a favicon, a bookmark search or a
small tree, 1 ms for a page of history, 2 to 3 ms for local suggestions.
Cancelling a call's task resumes it at once and stops the work in the
host; results of 64 KB or more decode off the main actor
([design notes](design-notes.md#service-calls-measured)).

What each host costs while it runs, measured with
[`Scripts/measure-services.py`](../Scripts/measure-services.py) on the
machine described under [Footprint](#footprint-and-launch-time): memory is
the growth of the whole app's physical footprint when the host starts,
latency the median of five calls.

| Service | Host | Memory | First call | Later calls |
|---|---|---|---|---|
| `bookmarks` reads, `changes` while the host is closed | none (Chromium's file) | 0 | – | – |
| `bookmarks` changes and searches | `chrome://bookmarks` | 21 MB | 137 ms | 1 ms |
| `history.search`, `remove` | `chrome://history` | 27 MB | 175 ms | 2 ms |
| `history.topSites()` | `chrome://new-tab-page-third-party` | 21 MB | 127 ms | 1 ms |
| `history.favicon(for:size:)` | `chrome://bookmarks` or `chrome://history`, whichever runs | 0 when one runs | 16 ms | 2 ms |
| `autocomplete` | `chrome://omnibox-internals` | 23 MB | 234 ms | 9 ms |
| Discarding | `chrome://discards` | 22 MB | 122 ms | 1 ms |

The Browser example uses them for address-field suggestions
(`Features/AddressBar`), a bookmark star and a Bookmarks menu
(`Features/Bookmarks`), a History menu (`Features/History`), and a start
page whose tiles come from `topSites()` and `bookmarks.recent()` through a
`CefBridge` (`Features/StartPage`). It
reads history when the menu bar opens, so at launch it starts no host.

### Zoom levels, search engines, browsing data and passwords

For a browser's own settings screens, CefChromium also reaches what
Chromium's settings pages change:

```swift
import CefChromium

let profile = CefProfile.default

// Sites with a zoom level of their own (chrome://settings/content/zoomLevels)
for site in try await profile.zoomLevels.sites() { print(site.host, site.percent) }
try await profile.zoomLevels.remove(host: "example.com")

// Search engines and the default (chrome://settings/searchEngines)
let engines = try await profile.searchEngines.engines()
let current = try await profile.searchEngines.defaultEngine()

// "Delete browsing data", no page needed
try await profile.browsingData.clear([.cookiesAndSiteData, .cache], in: .lastHour)

// The password manager (chrome://password-manager)
let saved = try await profile.passwords.list()
try await profile.passwords.add(url: URL(string: "https://example.com")!, username: "me", password: "…")

// Cameras and microphones, for a device picker (chrome://settings/content/camera)
let cameras = try await profile.captureDevices.list(.camera)
if let camera = cameras.devices.first { try await profile.captureDevices.setPreferred(camera, for: .camera) }

// Sites that handle a scheme (chrome://settings/handlers)
for handler in try await profile.protocolHandlers.list().handlers { print(handler.scheme, handler.host) }

// Autofill: addresses read and written, payment cards read without their numbers
try await profile.autofill.save(CefAutofill.Address(fields: [.fullName: "Ada Lovelace", .email: "ada@example.com"]))
let addresses = try await profile.autofill.addresses()
let cards = try await profile.autofill.paymentCards()   // "Visa ••••1111"

// Fonts and languages Chromium offers; the choices are preferences
let fonts = try await profile.chromiumSettings.fonts()
let languages = try await profile.chromiumSettings.languages()
try profile.preferences.set("Helvetica", for: .sansSerifFontFamily)

// Every Chromium tab's lifecycle (chrome://discards)
for tab in try await CefTabLifecycle.tabs() { print(tab.title, tab.state, tab.discardCount) }
```

| API | Chromium's service | Host |
|---|---|---|
| `zoomLevels` | The zoom-levels messages of `chrome://settings`' site-settings handler (`fetchZoomLevels`, `removeZoomLevel`) | `chrome://settings` |
| `searchEngines` | Its search-engines handler (`getCategorizedTemplateUrls`), read only | `chrome://settings` |
| `browsingData` | Its clear-browsing-data handler (`clearBrowsingData`), Chromium's `BrowsingDataRemover` | `chrome://settings` |
| `passwords` | `chrome.passwordsPrivate` | `chrome://password-manager` |
| `captureDevices` | Its media-devices handler (`initializeCaptureDevices`, `setPreferredCaptureDevice`) | `chrome://settings` |
| `protocolHandlers` | Its protocol-handlers handler (`observeProtocolHandlers`, `setDefault`, `removeHandler`, `setHandlersEnabled`) | `chrome://settings` |
| `autofill` | `chrome.autofillPrivate` | `chrome://settings` |
| `chromiumSettings` | Its font handler (`fetchFontsData`) and `chrome.languageSettingsPrivate` | `chrome://settings` |
| `CefTabLifecycle` | `discards.mojom.DetailsProvider` | `chrome://discards` |

These are WebUI message handlers rather than Mojo interfaces: the service
host defines `cr.webUIResponse` and `cr.webUIListenerCallback`, which the
handlers call back. Several of them stop the browser process with a
`CHECK` when given a value they do not know (an unknown content-setting
type, a deletion preference), so CefChromium sends only values built from
its own enums or read back from Chromium.

Some calls work only from a page in a window that shows, and are left out:

| Left out | From a hidden service host (CEF 158.0.6) |
|---|---|
| Choosing the default search engine (`setDefaultSearchEngine`) | Ended the browser process (a `CHECK`) |
| Clearing history and the download list through `clearBrowsingData` | Ended the browser process; `profile.history.remove(_:)` removes history |
| The 15-minute time range (Chromium's iOS one) | Ended the browser process |
| A password itself (`requestPlaintextPassword`) | Asks the user to authenticate with macOS, and never answered in 120 s |
| Clearing one site group (`clearSiteGroupDataAndCookies`) | Ended the browser process given an origin instead of Chromium's grouping key |
| Site permissions through the site-settings handler | Ended the browser process for an unknown type name; `profile.siteSettings` covers them through CEF |
| Payment cards' numbers, and saving or removing a card | Left out by design: `paymentCards()` copies only the label, name, network and expiry out of the host |

All of them work from `chrome://settings` or `chrome://password-manager`
shown in a Chrome-style window, where the user makes the choice.

None is available in an incognito profile, whose settings Chromium shows
in its original profile; the methods throw. A zoom level is saved by
zooming a page on the site (`CefPage.zoomLevel`); the handler can only
list and remove them. Removing one returns the site's open pages to the
default zoom, and CefKit reads their `zoomLevel` back. `changes` on
`zoomLevels`, `searchEngines`, `passwords`, `captureDevices`,
`protocolHandlers` and `autofill` reports changes while their host runs.
Chromium saves no address while `fillsAddresses` is off. The preferred
camera and microphone are the ones Chromium picks when a page asks for
none by `deviceId`; listing them asks macOS for nothing.
`CefTabLifecycle` lists Chrome-style pages and `CefChromeWindow` tabs, of
every profile; Alloy-style pages have no Chromium tab. Warm-call
latencies are in
[Settings services, measured](design-notes.md#settings-services-measured). Alloy-style pages (`CefWebView`) do not use the password
manager; Chrome-style pages fill and save with it.

Measured with an AppKit probe on CEF 158.0.6 (M2, macOS 27.2.1, AC power,
other builds running, 2026-11-29): the settings host's first call took
1.1 to 2.1 s, starting the host; then warm calls, p50 / p95 of 20:

| Call | p50 | p95 |
|---|---|---|
| `zoomLevels.sites()` | 0.5–0.9 ms | 1.4–2.4 ms |
| `searchEngines.engines()` (5 engines) | 0.9–1.6 ms | 5–15 ms |
| `passwords.list()` | 0.7–0.8 ms | 1.7–250 ms |
| `browsingData.clear([.cookiesAndSiteData, .cache], in: .lastHour)` | 7–10 ms (one run each) | |
| `passwords.add(…)` | 3.6 ms (one run) | |

### Chromium's tabs: windows, tabs and groups

Tabs that are Chromium's own (what `chrome.tabs`, `chrome.tabGroups`,
recently closed tabs and moving tabs between windows see) live in the
windows Chrome draws. CefChromium models them in three pieces, each
usable alone, all `@Observable`:

| | Type | What it is |
|---|---|---|
| Window | `CefChromeWindow` | One of Chromium's tabbed windows (a `Browser` of type `normal`): its tabs and groups in order, and the regions of the window the app fills |
| Tab | `CefTab` | A page's place in Chromium's tab model: its `page`, title, icon, loading, sound, pinning, group, selection; commands on itself |
| Group | `CefTabGroup` | A tab group: title, colour, collapsed, tabs |

The profile's `CefTabs` (`profile.tabs`) lists the windows and
follows Chromium from first use, so a tab interface draws Chromium's model
instead of keeping one: changes made by the app, by Chrome's commands and
shortcuts and by extensions all show up the same way.

`CefTabs` follows the events CEF and AppKit deliver anyway (a page
created or closed, each page's title, address, icon and loading, the page
a window shows, every Chrome command) and reads Chromium's tab model, in
a hidden service host, only when one of them reports a change to its
structure; the host closes a few seconds after. While nothing changes no
host runs. Two things CEF does not report (sound starting or stopping in
a tab, and an extension moving, pinning or grouping tabs) show at the
next read, or at once with `strip.observesChromiumEvents = true`, which
keeps one host listening to `chrome.tabs`' events (one renderer, about
30 MB). The Browser example turns it on while it is the active app.

```swift
import CefChromium

let window = try await CefChromeWindow.open(url: URL(string: "https://swift.org")!)
let tab = try await window.openTab(URL(string: "https://developer.apple.com")!)
try await tab.pin()
let group = try await window.profile.tabs.group([tab])
try await group?.setTitle("Reading")
try await tab.move(to: 0, in: window)
for tab in window.tabs {
    print(tab.title, tab.isPinned, tab.group?.title ?? "-", tab.page?.identifier ?? -1)
}
```

Each command asks Chromium; the properties change when Chromium reports
the change, a moment later. Commands: `select`, `close`, `pin`, `move(to:in:)`
(to another window too: the tab keeps its page, its history and its
`CefPage`), `duplicate`, `moveToNewWindow`, `setMuted`, `discard`; on
the strip `group`, `ungroup`, `select(_:)` for several tabs (Chromium's
multiple selection), `pin`/`move`/`close` for several, `reopenClosed(in:)`
(⌘⇧T); on a group `add`, `ungroup`, `close`, `move`, `moveToNewWindow`,
`setTitle`, `setColor`. `recentlyClosed` lists what Chromium can reopen
([Restoring tabs and sessions](#restoring-tabs-and-sessions)).

**The app's own tab interface.** Set `showsChromeUI` to `false` and
Chrome's tab strip and toolbar are covered by the app's `topBar` (and,
with tabs at the side, `sidebar`): they get no clicks, no keyboard focus
(focus that reaches them moves to the app's views) and no place in the
accessibility tree. `contentFrame` is where the page is, as it moves with
resizing, full screen, the bookmarks bar, infobars and the side panel; the
covered height is Chromium's (`topBarHeight`), since Chromium lays out its
window itself. `strip.layout = .vertical(width:)` turns on Chrome's
vertical tabs, which the `sidebar` covers.

```swift
import CefChromium
import SwiftUI

/// A tab bar drawn from the window's tabs: each button is a command to
/// Chromium, and the bar redraws when Chromium reports the change.
struct TabBar: View {
    let window: CefChromeWindow

    var body: some View {
        HStack {
            ForEach(window.tabs) { tab in
                Button(tab.title) { Task { try? await tab.select() } }
                    .fontWeight(tab.isActive ? .semibold : .regular)
            }
        }
        .padding(.leading, 80)  // the window buttons
    }
}

func dress(_ window: CefChromeWindow) {
    window.showsChromeUI = false
    window.setTopBar { TabBar(window: window) }
}
```

**Chromium's surfaces.** Bubbles, dialogs, the find bar and the status
bubble are surfaces of the window, with the policy, anchors and custom
presentations of a `CefWindow`'s ([Chromium's own interface](#chromiums-own-interface)):
`chromiumSurfacePolicy`, `setCustomPresentation(for:)`, `setFindBar`,
`setStatusBubble`, `onChromiumSurface`. Each surface belongs to the tab it
opened in (`surface.page`): switching tabs closes the bubbles about the
tab left, yours included, and keeps a tab's find bar for when it comes
back. With Chrome's UI covered, bubbles that hang from Chrome's toolbar go
under the app's top bar at the page's trailing edge unless an anchor says
otherwise (`chromiumSurfaceAnchor` on a view of the top bar). A tabbed
window adds kinds: `.tabSearch` (⇧⌘A, replaceable), `.tabGroupEditor` and
`.tabHoverCard`, and an extension's action popup (`.extensionPopup`)
opens here, which it does not in a `CefWindow`. `pageBar` holds a bar of
the app's along the top of the page, which is where `setFindBar` puts it.

```swift
import CefChromium
import SwiftUI

func dressSurfaces(_ window: CefChromeWindow) {
    window.setFindBar { session in
        TextField("Find on Page", text: Bindable(session).text)
            .onSubmit(session.next)
            .padding(6)
    }
    window.setCustomPresentation(for: .qrCode) { surface in
        Text(surface.url?.absoluteString ?? "").padding()
    }
}
```

**Tabs and pages.** Each tab is matched with its `CefPage` exactly:
a tab the app opens with `openTab` is known from its creation; a window's
active tab is the page shown in its window; a background tab is the one
page in its window with its address, and when several share one,
CefChromium mutes one of them through CEF for a moment and asks Chromium
which tab became muted. `openTab` makes the page with the app's
configuration and delegate (it starts in a window of its own, kept off
screen, and Chromium moves the tab in); tabs Chromium makes itself (an
extension's `chrome.tabs.create`, a duplicate, a reopened tab) have CefKit's
default configuration and reach `CefRuntime.onPageCreated`.

**Previews.** `tab.capturePreview()` captures a tab's page, a background
tab's too, as a small picture into `tab.preview` (with `capturedAt`):
about 80 ms each through the DevTools Protocol, so take them when an
overview opens or a tab is hovered, not continuously.

**Dragging tabs.** `CefTab.Transfer` is `Transferable` (the tab inside the
app, its address in Finder and other apps) and `tab.pasteboardItem` is the
same for AppKit dragging; the drop lands with `move(to:in:)` or
`group.add(_:)`.

**What Chromium does not allow.** Collapsing a group: Chromium grants
`chrome.tabGroups` to extensions only, and its group header takes no
accessibility action, click or key press sent to it (`setCollapsed` throws
`.unsupported`; `isCollapsed` follows an extension's collapsing). Renaming
and recolouring go through Chrome's own group editor, kept off screen. Tabs
cannot move between profiles: open the page in the other profile's window
and close it here. `chrome.tabs.remove` from a WebUI page ended the browser
process, so tabs close through CEF.

**Which host when.**

| You want | Use |
|---|---|
| A page inside your own SwiftUI or AppKit views | `CefWebView` (Alloy style; not a Chromium tab) |
| One page in a window, Chrome's pages and extensions working | `CefWindow` (a Chromium window of one tab, of type `popup`) |
| Several tabs Chromium knows, with Chrome's own UI | `CefChromeWindow` (or `CefRuntime.openChromeWindow`) |
| Your own tab interface over Chromium's tabs | `CefChromeWindow` with `showsChromeUI = false` and a `topBar` |
| Pages without a window (rendering, automation) | `CefWebView` offscreen |

The [design notes](design-notes.md#tabs-chromiums-tab-strip-under-the-apps-own)
record the measurements.

### Restoring tabs and sessions

Chromium keeps what closed, newest first, with each tab's history:
`strip.recentlyClosed` lists it (tabs, windows and groups, with
`tabCount`, `closedAt`, and for a tab its `windowID` and `index`), and
`strip.reopen(item)` brings one back as Chromium closed it: a tab in its
window at its place, a window with all its tabs and groups. The page is a
new `CefPage`, with its back and forward history. `reopenClosed(in:)`
is ⌘⇧T: the newest entry. Closing tabs updates the list; call
`refreshRecentlyClosed()` before showing it to be sure.

```swift
import CefChromium

let strip = CefProfile.default.tabs
for item in await strip.refreshRecentlyClosed() where item.kind == .window {
    print("Window of \(item.tabCount) tabs, closed \(item.closedAt?.formatted() ?? "-")")
}
if let tab = strip.recentlyClosed.first(where: { $0.kind == .tab }) {
    let window = try await strip.reopen(tab)
    print(window?.tabs.count ?? 0)
}
```

**After a relaunch.** CEF restores nothing by itself at startup. Chrome's
`session.restore_on_startup` is not acted on, and after a crash Chromium
lists nothing from the previous run and shows no "Restore pages?" bubble.
CefChromium keeps the facts instead: `strip.previousSession` says how the
previous run of the app ended (`.clean` after the app's quit, `.crashed`
otherwise) and which windows and tabs it had, and
`restorePreviousSession()` opens them again. After a clean quit they come
back as Chromium closed them, history, groups and pinning included: the
app's quit closes each of Chromium's windows as a window (which Chromium
records whole) before CefKit closes the rest. After a crash only the
tabs' addresses and pinning are left (`keepsHistory` is `false`), which
CefChromium saves as the windows change. Restored windows reach
`onWindowOpened` like any other, so the app's views go on them. So the
app decides: restore at launch, ask in its own interface, or ignore it
(`discardPreviousSession()`):

```swift
import CefChromium

let strip = CefProfile.default.tabs
if let session = strip.previousSession {
    switch session.exit {
    case .clean:
        try await strip.restorePreviousSession()
    case .crashed:
        print("Reopen \(session.windows.count) windows?")  // ask in the app's own UI
    }
}
```

Incognito profiles have no previous session. The Browser example's
Settings › On startup restores after a quit; after a crash it opens a new
window and a small prompt to reopen the others.

## Extensions

Chrome style runs Chrome's own extension system: extensions users install
from the Chrome Web Store or `chrome://extensions`, and ones the app
installs. CefSwift ships no extension of its own.

What works where, in CEF 156 (SelfTest's `extensions` group checks each
row with a test extension):

| | `openChromeWindow` (Chrome's window) | `CefWindow` | Alloy views (`CefWebView`, offscreen) |
|---|---|---|---|
| Content scripts, `declarativeNetRequest`, `webRequest` | yes | yes | yes |
| Background service worker, `storage`, `cookies`, `bookmarks`, `history`, `downloads`, `alarms`, `offscreen`, native messaging | yes | yes | (runs for the profile) |
| `chrome.tabs` / `chrome.windows` | real tabs and windows | each `CefWindow` is a `popup`-type window of one tab | not listed as tabs |
| `chrome.tabs.group`, `tabs.move`, `chrome.tabGroups` | yes | refused ("Tabs can only be moved to and from normal windows") | — |
| `tabs.create`, `windows.create`, `runtime.openOptionsPage()` | adds a tab to that window | opens a Chrome window → `onChromeTab` | — |
| Action popups (toolbar button, `chrome.action.openPopup()`) | yes | no: Chromium has no toolbar for popup-type windows | no |
| Chrome's extensions menu (puzzle piece) | yes | with `toolbar: .chrome` | no |
| Context-menu items extensions add | yes | yes, in `CefContextMenu` | yes |
| `chrome_url_overrides` (new tab page) | Chrome's new tabs | `chrome://newtab` loads | — |
| Chrome Web Store "Add to Chrome" | yes | yes | no |

The store's page says "Switch to Chrome to install extensions" because
CEF's user agent names Chromium, not Google Chrome; Add to Chrome works
regardless, through the store's own `chrome.webstorePrivate` API, and shows
Chromium's install dialog ("Add “…”?") over the window, a surface of kind
`.extensionInstallPrompt`. No user agent change is needed or made.

### The profile's extensions

With `CefChromium`, `profile.extensions` is Chromium's list for a profile,
observable:

```swift
import CefChromium

let extensions = profile.extensions
for item in try await extensions.refresh() {
    print(item.name, item.version, item.isEnabled, item.installSource)
}
try await extensions.setEnabled(false, for: "ddkjiahejlhfcafbddmgiahcphecmpfh")
try await extensions.setAllowedInIncognito(true, for: "ddkjiahejlhfcafbddmgiahcphecmpfh")
try await extensions.checkForUpdates()
for await _ in extensions.changes { print(extensions.installed.count) }
```

- `installed` is the list as last read, sorted by name, and stays current
  while the app uses it: after each change made through this API, and as
  Chromium reports installs, updates and removals, the user's in Chrome's
  interface included. A SwiftUI view that reads it updates by itself.
- A `CefExtension` has its `id`, `name`, `version`, `description`, `icon`,
  `state` (`.enabled`, `.disabled`, `.terminated`, `.blocklisted`),
  `installSource` (`.webStore`, `.unpacked`, `.external`, `.policy`, …),
  `permissionWarnings` (the lines Chrome shows), `hosts` and `siteAccess`,
  `isAllowedInIncognito`, `optionsURL`, `homepageURL`, `webStoreURL`,
  `commands` (with their shortcuts), `action` and `replacedPages`.
- `action` is the toolbar action its manifest declares: `title`,
  `popupURL` and `icon`. What an extension sets later per tab (badge text,
  title, icon) Chromium keeps to itself and its own toolbar: no API reads
  it, so an app's toolbar shows the declared action.
- `replacedPages[.newTab]` is the page an extension puts in place of the
  new tab page (`chrome_url_overrides`). Chromium shows it for
  `chrome://newtab`; an app with a start page of its own decides whether to
  open that instead.
- `uninstall(_:)` removes an extension without asking: ask first, as
  Chrome does. `setSiteAccess(_:for:)`, `setPinnedToToolbar(_:for:)`,
  `reload(_:)`, and developer mode: `setDeveloperModeEnabled(_:)`,
  `loadUnpacked(at:)` (Chrome's "Load unpacked") and `pack(_:privateKey:)`
  (its "Pack extension", which writes a `.crx` and its key).
- Incognito profiles share the default profile's extensions, which run
  there only when allowed. CEF's `CefProfile.incognito()` is an in-memory
  profile of its own, and extensions allowed in incognito did not run in
  it in SelfTest; they do in Chrome's own incognito windows.

### Installing extensions with the app

`CefRuntime.Configuration.extensions` installs extensions in every
profile, incognito ones aside:

```swift
var configuration = CefRuntime.Configuration.chrome
configuration.extensions = [
    // Downloaded from the Chrome Web Store in the background on first start.
    .webStore("ddkjiahejlhfcafbddmgiahcphecmpfh"),
    // A package the bundle carries (cefapp.json "extensions"), installed
    // without a download.
    .package(at: Bundle.main.resourceURL!.appendingPathComponent("Extensions/Helper.crx"),
             id: "kpdaoijgjogphaiahlmcjhhfknhnllkc", version: "1.0"),
    // An unpacked directory, loaded at every start as a developer's.
    .unpacked(at: Bundle.main.resourceURL!.appendingPathComponent("Extensions/DevExtension")),
]
```

- `.webStore` and `.package` use Chromium's mechanism for extensions other
  programs install: CefKit writes `External Extensions/<id>.json` in the
  root cache directory, which Chromium reads at start-up. Chromium installs
  such an extension disabled until it is accepted; `profile.extensions`
  accepts the configured ones the first time it reads the list, once, so a
  user who turns one off later keeps it off. Users can remove them, and
  Chromium does not install a removed one again. Taking an extension out
  of the configuration removes CefKit's file for it, and Chromium then
  treats it as withdrawn by the program that added it.
- Until Chromium has installed one, its identifier is in
  `profile.extensions.pendingInstallations`. Chromium reports no progress
  and no failure for these: offline, or with an identifier the store does
  not have, it stays pending, and Chromium tries again at its next start
  and on its update schedule.
- `.webStore` extensions update as store installs do. A `.package`
  installs again when its `version` changes.
- To ship one in the bundle, list it in `cefapp.json`'s `extensions`
  (`"extensions": ["Extensions/Helper.crx"]`), or Xcode's `CEF_EXTENSIONS`
  build setting: both tracks copy `.crx` packages and unpacked directories
  into `Contents/Resources/Extensions`, which the app's signature seals.
  `cef doctor` reads each: a package's identifier from its CRX3 header,
  checked against its key; a directory's manifest, and its identifier
  from its `key` (without one, Chromium derives the identifier from the
  install path, which moves with the app). It warns about code inside one.
  Make a `.crx` with `chrome://extensions`' Pack extension or
  `profile.extensions.pack(_:privateKey:)`, and keep the key.
- `.unpacked` uses `--load-extension`. Chromium 156 still honours it in
  CEF (Chrome stopped in its branded builds); the extension is listed as a
  developer's and comes back at each start even if removed.
- Enterprise policy (`ExtensionInstallForcelist`, `ExtensionSettings`)
  applies through `enterprisePolicy` only when it is mandatory: set by a
  configuration profile or `/Library/Managed Preferences`. Chromium
  rejects these policies as recommended values (`defaults write`), which
  is all an app can write itself, so they are for administrators, not for
  apps; `chrome://policy` shows them as errors otherwise.

### Toolbars, popups and the Web Store

In windows with Chrome's toolbar (`openChromeWindow`, and a `CefWindow`
with `toolbar: .chrome`), Chrome's extensions button and menu work as in
Chrome; the menu is a surface of kind `.extensionsMenu`, and an action's
popup `.extensionPopup`, which CefChromium anchors and dismisses like its
other surfaces.

An app's own toolbar lists `installed` and shows each `action.icon`. For
the popup, Chromium offers no way to open an extension's popup in a window
without its toolbar, so the Browser example shows the action's `popupURL`
in a small Chrome-style window of its own under the button
(`Examples/Sources/Browser/Features/Extensions`): the popup runs with the
extension's APIs, but its "current window" is its own and the click grants
no `activeTab`.

```swift
import CefChromium
import SwiftUI

struct ExtensionButtons: View {
    let extensions: CefExtensions
    let open: (URL) -> Void

    var body: some View {
        ForEach(extensions.installed.filter { $0.isEnabled && $0.action != nil }) { item in
            Button {
                if let popup = item.action?.popupURL { open(popup) }
            } label: {
                if let icon = item.action?.icon ?? item.icon { Image(nsImage: icon) }
            }
            .help(item.action?.title ?? item.name)
        }
    }
}
```

### Native messaging hosts

Password managers and other desktop apps talk to their extensions through
native messaging hosts: a program the extension starts with
`chrome.runtime.connectNative` or `sendNativeMessage`, found through a
manifest the app installs for each browser it supports. 1Password and
Bitwarden install theirs for Google Chrome, in
`~/Library/Application Support/Google/Chrome/NativeMessagingHosts`, not
for an app built on CEF. Chromium in CEF looks only in
`NativeMessagingHosts` in the root cache directory and in
`/Library/Application Support/Chromium/NativeMessagingHosts`.

`nativeMessagingHostDirectories` lists more directories to take hosts
from. The `.chrome` preset lists
`CefRuntime.Configuration.chromeNativeMessagingHostDirectories`: Google
Chrome's (stable, Beta, Dev and Canary) and Chromium's in the user's
Application Support, and Google Chrome's in `/Library/Google/Chrome`. The
other presets list none.

```swift
var configuration = CefRuntime.Configuration.chrome
// Chrome's and Chromium's hosts, then Brave's.
configuration.nativeMessagingHostDirectories = CefRuntime.Configuration.chromeNativeMessagingHostDirectories + [
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts"),
]
```

At start-up CefKit links each manifest in those directories into the root
cache directory's `NativeMessagingHosts`, where Chromium reads it when an
extension connects. The first directory with a host's name wins it, and a
manifest the app writes there itself wins over all of them and is never
replaced. Links to hosts that are gone are removed. A host installed while
the app runs is found at its next start.

A host answers only the extensions its manifest's `allowed_origins` names,
by identifier, so an extension installed from the Chrome Web Store reaches
its own app's host, as in Chrome. The host also learns the calling
extension and can check the app that started it: the desktop app decides
whether to trust a browser it does not know, and some ask the user or
refuse until it is added to their list of browsers. SelfTest's
`extensions` group checks the lookup, `connectNative`, `sendNativeMessage`
and an uninstalled host with an echo host of its own; it does not run any
password manager's host.

### Trust

Extensions are third-party code with the reach Chrome gives them, inside
the app's browser processes: they read and change the pages they have
access to, see requests, and can talk to native messaging hosts the user
installed (in the root cache directory and the directories
`nativeMessagingHostDirectories` lists). The app controls which can be
installed: CefChromium's `installed` and `uninstall`, the configuration's
list, and, on managed Macs, the administrator's policies. Extensions run
in incognito only when allowed, one by one; they never run in Alloy-style
pages' own interface, but their content scripts and network rules do
apply to pages there.

## Input events

`CefPage` sends clicks, keys, scrolls and gestures straight to a page's
web content, with CEF's portable input events. The same calls drive a
windowed page, a Chrome-style one and an offscreen one, with no AppKit
events, no DevTools session, and events the page sees as trusted
(`isTrusted`), so automation and agents can drive any page:

```swift
page.hostViewDidBecomeKey()                    // keys go to the focused page
page.click(at: CGPoint(x: 120, y: 105))        // points from the view's top-left
page.typeText("Ada Lovelace")
page.press(.enter)
page.press(CefKeyboardInputEvent.Key("a"), modifiers: [.command])
page.scroll(at: CGPoint(x: 200, y: 200), by: CGVector(dx: 0, dy: -300))   // down

// One event at a time, with every field:
page.send(CefMouseInputEvent(.down, at: CGPoint(x: 10, y: 10), button: .right, clickCount: 1))
page.send(CefGestureInputEvent(.pinchUpdate, at: CGPoint(x: 200, y: 200), scale: 1.1))
```

- Positions are points from the top-left of the page's view. The screen
  position each event also carries is worked out from the view's window.
- Keys carry their identity and text as they are (Chromium's DOM code and
  DOM key), so the result does not depend on the Mac's keyboard layout.
  `typeText(_:)` sends a key down, a character and a key up per
  character; a US keyboard's key for it gives `KeyboardEvent.code`.
  `CefKeyboardInputEvent(_:)` converts an `NSEvent` with Chromium's own
  mapping and the current layout.
- Events go to web content only: no AppKit control, menu or input method
  sees them. Command-A reaches the page's key listeners, and does not
  select all, which on the Mac is the Edit menu's work; use `selectAll()`.
- Chromium routes input by hit-testing what the page has drawn, and
  drops events sent before the page's first frames.

How long events take to reach a page is in
[Portable input events, measured](design-notes.md#portable-input-events-measured).

The offscreen methods (`sendMouseMove(to:modifiers:)` and the rest, see
[Offscreen rendering](#offscreen-rendering)) remain for hosts that
forward AppKit events to an offscreen page.

## DevTools

`page.devTools` speaks the
[Chrome DevTools Protocol](https://chromedevtools.github.io/devtools-protocol/)
in-process, without a debugging port:

```swift
try await page.devTools.send("Emulation.setDeviceMetricsOverride",
    ["width": 390, "height": 844, "deviceScaleFactor": 3, "mobile": true])
try await page.devTools.send("Network.enable")
for await event in page.devTools.events("Network.responseReceived") {
    print(event["response"]["url"].stringValue ?? "")
}
```

`send(_:_:)` waits for the page to be created and returns the result as
`CefJSON`; `send(_:_:as:)` decodes it. A protocol error throws
`CefDevToolsError`. `events(_:bufferingPolicy:)` streams one event's
parameters until the page closes or the consuming task is cancelled;
enable the event's domain first. A consumer that falls behind keeps the
newest 1,000 events (`CefDevTools.defaultEventBuffering`); pass
`.unbounded` to keep every one.

### Typed commands

A `CefDevToolsCommand` is a command with typed parameters and a typed
result, and a `CefDevToolsEvent` an event with typed parameters. CefKit
declares the commands an agent or an automated browser needs to see and
drive a page, under `CefDevTools`: `Page.CaptureScreenshot`,
`Accessibility.GetFullAXTree`, `DOMSnapshot.CaptureSnapshot` and
`Input.DispatchMouseEvent`, `DispatchKeyEvent` and `InsertText`. Input
reaches windowed and offscreen pages alike, in CSS pixels from the
viewport's top left.

```swift
let devTools = page.devTools
// What the page shows, as assistive apps see it.
let tree = try await devTools.send(CefDevTools.Accessibility.GetFullAXTree())
let buttons = tree.nodes.filter { $0.role == "button" }

// Where things are, with every frame's nodes and their bounds.
let snapshot = try await devTools.send(CefDevTools.DOMSnapshot.CaptureSnapshot())

// Click, then type.
for kind in [CefDevTools.Input.DispatchMouseEvent.Kind.pressed, .released] {
    try await devTools.send(CefDevTools.Input.DispatchMouseEvent(
        kind, at: CGPoint(x: 160, y: 100), button: .left, clickCount: 1))
}
try await devTools.send(CefDevTools.Input.InsertText("hello"))

let screenshot = try await devTools.send(CefDevTools.Page.CaptureScreenshot(format: .jpeg, quality: 70))
```

Declare any other command or event the same way:

```swift
struct RequestWillBeSent: CefDevToolsEvent {
    static let method = "Network.requestWillBeSent"
    struct Request: Decodable, Sendable { var url: String }
    var request: Request
}

try await page.devTools.send("Network.enable")
for await event in page.devTools.events(RequestWillBeSent.self) {
    print(event.request.url)
}
```

A typed command's parameters are encoded once into the message, and its
result is decoded straight from the reply's bytes, as with
`send(_:_:as:)`, with no `CefJSON` tree in between. A typed event stream
decodes each event from Chromium's buffer the same way, and an event
that does not decode is dropped and logged. The saving is small next to
what Chromium does: decoding a reply holding a 4 MB image took 14.8 ms
typed against 15.9 ms through `CefJSON` and `Data(base64Encoded:)`, and a
whole-page PNG of a 1600 × 1000 window at 2× took about 210 ms either way,
nearly all of it Chromium's (median of 12 and 15 runs, release build, M2,
macOS 27.2.1 on AC power with other builds running, CEF 158.0.6, 2026-11-28).

`DOMSnapshot` bounds are in device pixels, CSS pixels times
`window.devicePixelRatio` (2 on a Retina display, and more when the page
is zoomed); divide by it for the coordinates `Input` takes.

`page.showDevTools()` opens the DevTools window, and
`showDevTools(inspecting:)` inspects the element at a point in view
coordinates.

## Compatibility with bot protection

Sites behind bot protection read what a page can observe about the browser
and compare it with what stock browsers show. A CefSwift browser is the
browser a person is using; this section lists what CefSwift itself adds
that a page can observe, the settings that decide how the app names itself,
and the differences from Google Chrome that come with CEF.
`Scripts/compat-matrix.py` measures all of it against local and public
test pages, in each kind of host, with each feature on by itself, and in
Chrome for comparison.

### What a page sees of CefSwift

Nothing, for a page that uses no bridge, user script or DevTools
feature: no global, no injected script, no DevTools session, and
`navigator.webdriver` is `false`. No preset passes a switch that sets it
(`--enable-automation`, `--headless`, `--remote-debugging-pipe`,
`--remote-debugging-port=0`); `remoteDebuggingPort` does not either, but
it opens a debugging port to anything on the machine, so leave it `nil` in
shipping apps.

Bridges, user scripts and `evaluateJavaScript(_:)` run in the helper's
renderer code with the V8 API, without the DevTools Protocol. A page sees
a bridge's global, where `access` allows it, and what a user script or an
evaluated script does, and nothing else: the bridge's functions are native
functions, and scripts leave no `sourceURL`. A script that returns a
promise is awaited through the promise's `then`, which the page could
replace.

### Features that use the DevTools Protocol

These attach `devTools` to the page. CEF keeps the session attached
until the page closes. An enabled domain can be seen. A session with no
domain enabled showed no difference in what `Scripts/compat-matrix.py`'s
probe page reads (`Scripts/compat/probe.html`: whether `console` calls
read an `Error`'s properties, the time to log a large object, the time a
`debugger` statement takes, automation globals, `navigator.webdriver`,
window geometry, focus and visibility, animation frame rate, plugins,
client-hint brands, codecs, WebGL, permissions, voices, media devices),
measured with CEF 156.0.28 on 2026-11-13 in a windowed and an offscreen
page. That is what those probes found, not a guarantee about every
measurement a page can make.

| Feature | What attaches | What a page can observe |
|---|---|---|
| `page.devTools` | Whatever you send; CefKit's features share the session, and a domain stays enabled until every `X.enable` sent through it has had its `X.disable` | `Runtime.enable` makes every `console` call serialize its arguments: logging a large object takes 2–3 times as long. `Debugger.enable` stops the page at `debugger` statements. `Page.enable`, `Network.enable` and the like: nothing measured. |
| `services.systemMediaDecoders = .audio` | The media shim, in every document's main world, before its scripts | In `Scripts/compat-matrix.py` (windowed and offscreen, CEF 158.0.6), only the AAC answer differs: `canPlayType` says `probably` for AAC where the other cells say `""`. The replaced functions print as native code but are constructible and have a `prototype` ([System media decoders](#system-media-decoders)). |
| CefPasskeys' `CefPasskeyController` | `WebAuthn`, `Debugger`, `Page` and `Runtime`, for the page's lifetime | Each `debugger` statement takes about 10 ms (the controller resumes at once), and `console` calls serialize their arguments as above. Leave passkeys to Chromium (no controller) for pages that show sites you do not control. |
| `evaluateJavaScript(_:userGesture: true)` | `Runtime.evaluate`, no domain | The gesture itself. |
| `snapshot()` of a windowed page | `Page.captureScreenshot`, no domain | Nothing measured. An offscreen page's snapshot is the frame its view shows, with an open `<select>` list or date picker drawn in, and uses no protocol. |
| `discard()`, `discardBlockers()` | `DOMDebugger.getEventListeners` on every frame's window, reached with `Runtime.evaluate`, `Page.getFrameTree` and `DOM` look-ups, and for a cross-site frame a session attached with `Target.attachToTarget` and detached again; no domain | Nothing measured; the page is about to be unloaded. |
| `profile.clearSiteData(for:types:)` | `Storage.clearDataForOrigin` in one of the profile's live pages, no domain | Not measured; the page it runs in may be on another site. |
| Offscreen accessibility actions | `Accessibility` for the length of one lookup; `DOM.focus`, `DOM.scrollIntoViewIfNeeded`; `Input.insertText` only for a field that takes no input-method text | Nothing measured. Only an assistive app's actions use it. |

CefKit's internal services (tab discarding, and CefChromium's bookmarks,
history and suggestions) run in hidden pages that show Chromium's own
pages, and attach no DevTools session.

### How the app names itself

`CefRuntime.Configuration.userAgent` sets the `User-Agent` header and
`navigator.userAgent`:

| Choice | `User-Agent` | Client hints |
|---|---|---|
| `.chromium` (default) | `… AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36` | All |
| `.appendingProduct("MyApp/1.0")` | `… Chrome/158.0.0.0 MyApp/1.0 Safari/537.36` | All |
| `.replacingProduct("MyApp/1.0")` | `… (KHTML, like Gecko) MyApp/1.0 Safari/537.36` | All |
| `.custom("…")` | That string | Low-entropy ones only: `getHighEntropyValues()` returns no versions or architecture |

The client hints (`Sec-CH-UA` and `navigator.userAgentData`) name the
brands `Chromium` and a GREASE brand, as every Chromium build does; Chrome
adds `Google Chrome`. CEF has no setting for them. The DevTools Protocol's
`Emulation.setUserAgentOverride` changes them per page, at the cost of
an attached session. Sites look for an engine they know in the
`User-Agent`, compare it with the client hints, and compare both with what
the page can measure; a `User-Agent` that names another browser than the
one running fails those comparisons.

### Offscreen pages

An offscreen page reports the window it is shown in: `screenX`,
`screenY`, `outerWidth` and `outerHeight` are the window's,
`screen.availWidth` and the like leave out the menu bar and the Dock,
`screen.colorDepth` and `devicePixelRatio` are the display's, and
`document.visibilityState` follows whether the view can be seen. Pages lose
focus when the view stops being first responder in the key window, as in a
browser window. `CefOffscreenViewInfo` carries these values; a custom
`CefOffscreenHost` should fill in all of them. Chromium times the frames
itself at the page's frame rate (`.offscreen(frameRate:)`, 60 by
default), so `requestAnimationFrame` runs as often as in a window.

### Google sign-in

Google refuses sign-in from browsers it takes for embedded ones, with
"Couldn't sign you in: This browser or app may not be secure". CefSwift
adds nothing to a Chrome-style page that a page can observe (above), and
no preset passes a switch Google's check looks for: no
`--enable-automation`, no debugging port, and `navigator.webdriver` is
`false`.

Measured with CEF 158.0.6 on 2026-11-28, without credentials, with the
Compat example (`-url https://accounts.google.com/ -script
Scripts/compat/google-signin.js`), which types an address into the
identifier step and presses Next.

| Host, preset | Identifier step |
|---|---|
| `CefWindow`, `.chrome` | Account lookup ("Couldn't find this account" for an address that has none) |
| `CefWindow`, `Configuration()` | Same |
| `CefWebView` windowed, `.embedded` | Same |
| `CefWebView` offscreen, `.embedded` | Same |

No host got the "may not be secure" page at the identifier step. After
six tries in ten minutes from one address, Google asked every host for a
CAPTCHA ("Type the text you hear or see"), as it does for any browser
that signs in repeatedly. Without an account the measurement stops
before the password step, where Google can still refuse a browser. Not
measured, but each changes what the sign-in page sees and so could
change Google's answer:

- A `.custom` user agent, which drops the client hints' versions, or one
  that names another browser than the one running.
- DevTools Protocol features attached to the page, such as
  `CefPasskeyController` (`Debugger`, `Runtime`), and
  `remoteDebuggingPort`.
- Bridges or user scripts that change what the sign-in page reads.

Sign in to Google in a Chrome-style page with none of them, on the
`.chrome` preset.

### Differences that stay

These come with CEF and Chromium as CefSwift uses them; no setting of
CefSwift's changes them, and some need a different Chromium build:

- **Client hint brands**: `Chromium` and no `Google Chrome`, as above.
- **Codecs**: CEF's standard builds have no H.264, AAC or HEVC, so
  `canPlayType('video/mp4; codecs="avc1.42E01E"')` returns `""` where Chrome
  returns `"probably"`. Adding them takes a CEF build with
  `proprietary_codecs` and the licenses that come with them. The
  experimental `services.systemMediaDecoders` answers `"probably"` for
  AAC and the other system audio codecs with `.audio`, and for H.264 and
  HEVC with `.video`; [System media decoders](#system-media-decoders)
  lists what else a page can tell from it.
- **Google services**: no Google network voices for speech synthesis
  (Chrome lists about 20 more), no Safe Browsing, sync or Chrome's own
  browser sign-in. Signing in to Google's sites is another matter; see
  [Google sign-in](#google-sign-in).
- **Alloy style** (`CefWebView`): CEF answers Chromium's media permission
  check with "allowed", so `navigator.mediaDevices.enumerateDevices()`
  lists every camera, microphone and speaker before the user grants
  anything, where Chrome lists one of each kind. Chrome-style pages
  (`CefWindow`) list what Chrome lists. Browse the web in
  `CefWindow`.
- **The window**: `outerHeight - innerHeight` is your window's title bar
  and toolbar, not Chrome's; it is what the window is.

## Serving your own content

Declare the scheme in the configuration, then register a handler once
Chromium is running, before any page loads from it. In a `CefSwiftApp`, the
app's `init()` is the place:

```swift
@main
struct MyApp: CefSwiftApp {
    static var runtimeConfiguration: CefRuntime.Configuration {
        var configuration = CefRuntime.Configuration.embedded
        configuration.customSchemes = [CefCustomScheme(name: "app")]
        return configuration
    }

    init() {
        let webRoot = Bundle.main.resourceURL!.appending(path: "web")
        CefRuntime.shared.registerSchemeHandler(
            scheme: "app", handler: CefDirectorySchemeHandler(directory: webRoot))
    }

    var body: some Scene {
        WindowGroup { CefWebView(url: URL(string: "app://local/index.html")!) }
    }
}
```

`CefDirectorySchemeHandler` serves files from a folder, with MIME types from
file extensions, and never outside that folder: a symbolic link is followed
only when its target lies inside the folder. For generated content,
implement `CefSchemeHandler`:

```swift
struct Pages: CefSchemeHandler {
    func response(for request: CefSchemeRequest) async -> CefSchemeResponse {
        CefSchemeResponse(mimeType: "text/html", body: Data("<h1>\(request.urlString)</h1>".utf8))
    }
}
```

A handler registered with the runtime serves every profile, present and
future, incognito and persistent ones included. A profile can serve a
scheme its own way: `profile.registerSchemeHandler(scheme:domain:handler:)`
takes the place of the runtime's handler for that scheme and domain in
that profile alone, and `profile.removeSchemeHandler(scheme:domain:)` brings
the runtime's back. `CefRuntime.shared.removeSchemeHandler(scheme:domain:)`
removes the runtime's from every profile without one of its own.

```swift
let preview = CefProfile.incognito()
preview.registerSchemeHandler(scheme: "app", handler: CefDirectorySchemeHandler(directory: URL(filePath: "/tmp/draft")))
```

The default `CefCustomScheme` options make the scheme
standard, secure, CORS-enabled and fetchable; pass `options:` to change
them.

### Where a handler runs

Chromium asks for responses on its IO thread and never waits there for
the handler: `response(for:)` runs with the handler's own isolation.

| Handler | Runs on | For |
|---|---|---|
| A `Sendable` type, as above | Swift's concurrent executor, many requests at once | Computing or looking up a response |
| Isolated to `CefIOActor` | Chromium's IO thread, without a hop | Quick answers from state kept there, such as a cache; never blocking |
| Isolated to `@MainActor` | The main thread | Reading your app's model |

```swift
@MainActor
final class LibraryPages: CefSchemeHandler {
    let library: Library
    init(library: Library) { self.library = library }

    func response(for request: CefSchemeRequest) async -> CefSchemeResponse {
        CefSchemeResponse(mimeType: "text/html", body: Data(library.html.utf8))
    }
}
```

### Large and streamed bodies

A body is `.data(_:)`, `.file(_:)` or `.stream(_:length:)`. Chromium reads
a file or a stream as the page consumes it, never more than about a
megabyte ahead, so a 200 MB response costs about 12 MB of memory instead
of 200 MB. A file is read straight into Chromium's buffer as the page
asks for more, on Chromium's thread pool. A stream is any
`AsyncSequence` of `Data`; give its length when you know it.

```swift
struct Media: CefSchemeHandler {
    let library: MediaLibrary

    func response(for request: CefSchemeRequest) async -> CefSchemeResponse {
        guard let file = library.file(for: request.url) else { return .notFound() }
        return CefSchemeResponse(mimeType: "video/mp4", body: .file(file))
    }
}

struct Generated: CefSchemeHandler {
    func response(for request: CefSchemeRequest) async -> CefSchemeResponse {
        let chunks = AsyncThrowingStream<Data, any Error> { continuation in
            Task {
                for part in 0..<100 { continuation.yield(Data("part \(part)\n".utf8)) }
                continuation.finish()
            }
        }
        return CefSchemeResponse(mimeType: "text/plain", body: .stream(chunks))
    }
}
```

A request with a single `Range` header, as `<video>` and `<audio>` send
when they seek, gets `206 Partial Content` with only those bytes, or `416`
past the end, for any body whose length is known; a file skips to the
range without reading what comes before. Responses with a known length
carry `Accept-Ranges: bytes`. A handler that sets a status other than 200
answers ranges itself.

## Playing streaming services

Streaming services protect their video with DRM, which browsers expose
through Encrypted Media Extensions (EME). Chromium in CefSwift has Widevine;
the system's WebKit, which an app can show beside it in a `WKWebView`, has
FairPlay:

| | Chromium (`CefPage`) | WebKit (`WKWebView`) |
|---|---|---|
| DRM | Widevine, downloaded from Google at run time; Clear Key | FairPlay Streaming; Clear Key |
| Widevine level | Software (L3), host not verified (no VMP) | — |
| Video codecs | VP8, VP9, AV1; clear H.264 and HEVC only with the experimental [system media decoders](#system-media-decoders) | H.264, HEVC, VP9, AV1 |
| Audio codecs | Opus, MP3 and other open formats; clear AAC only with the system media decoders | AAC and the open formats |
| Needs | Nothing for test streams and services that accept L3 | Nothing: no entitlement, licence or signing |
| Plays Netflix-class services | No: they require VMP | Yes, as Safari does (see [Services](#services)) |

The short version: services that play in Safari play in a `WKWebView`,
and Chromium plays Widevine content that does not require a verified host.
An app that needs both shows streaming sites in WebKit and everything else
in Chromium, as the Browser example does ([WebKit and
FairPlay](#webkit-and-fairplay)).

### Widevine in Chromium

CEF does not ship Google's Widevine content decryption module (CDM).
Chromium's component updater downloads it from Google into the profile
directory, `<rootCacheDirectory>/WidevineCdm/`, on the user's Mac.
`configuration.services.protectedMedia` decides whether it does:

| `services.protectedMedia` | Effect |
|---|---|
| `.automatic` | The component updater runs and fetches Widevine, whatever `services.componentUpdates` says. The default, and the `.chrome` preset's. |
| `.disabled` | CefSwift does not ask for the CDM. With `services.componentUpdates = .disabled`, as in the `.embedded` preset, Chromium registers no component, neither downloads the CDM nor loads one already on disk, and refuses `com.widevine.alpha`. With component updates on, Chromium registers Widevine with its other components, and its updater has no way to leave one out: it downloads the CDM at its first check, about a minute after start-up, and pages can use it from then on. |
| `.preinstalled(widevineDirectory:)` | As `.automatic`, and copies a CDM your app carries into the profile before Chromium starts, so protected media works on first launch and offline. Only for apps licensed by Google to distribute the CDM. |

With the updater on, CefSwift asks for Widevine as soon as the app creates
its first page (Chromium's update service fetches nothing before that),
and the download takes from a few seconds to tens of seconds; left to
itself the updater would wait a minute. Clear Key (`org.w3.clearkey`) is built in and works in every mode.

```swift
var configuration = CefRuntime.Configuration.embedded
configuration.services.protectedMedia = .automatic

// Later, for example before showing a player:
switch try await CefRuntime.shared.installWidevine() {
case .installed(let version): print("Widevine \(version)")
case .failed: print("Could not fetch Widevine; offline?")
default: break
}
```

`CefRuntime.shared.widevine` reports `.unavailable`, `.notInstalled`,
`.installing`, `.installed(version:)` or `.failed` at any time. Pages that
asked for `com.widevine.alpha` before it arrived ask again when reloaded.

What Chromium in CefSwift plays with Widevine is content that accepts a
software CDM on an unverified host, in VP9 or AV1 video with Opus audio:
Google's and Shaka Player's test streams, `browser://playground/` in the
Browser example, and services that do not require a verified host.

**Codecs.** CEF's official builds leave out H.264, HEVC and AAC: they are
patent-licensed, and Chromium includes them only in Google Chrome. Content
that offers only those codecs does not play in Chromium here, protected or
not. Enabling them takes a CEF built with `proprietary_codecs=true
ffmpeg_branding=Chrome`, which CefSwift does not use. The experimental
[system media decoders](#system-media-decoders) play clear AAC, H.264 and
HEVC with macOS's decoders, at a cost for video; encrypted media in those
codecs still does not play.

**Verified Media Path.** Widevine on desktop has a second requirement that
the major services enforce: the browser binary that hosts the CDM must carry
a Verified Media Path (VMP) signature from Widevine. The CDM reports to the
licence server whether its host is verified, and services such as Netflix
refuse licences to an unverified one (Netflix reports error M7121-1331).
Chrome has it (`Google Chrome Framework.sig`); CEF builds do not, and
CEF 156 passes the CDM no host binary to verify at all: with
`--vmodule=cdm_host_files=1`, the CDM process logs `InitVerification:
Calling VerifyCdmHost_0() with 1 files`, the CDM itself, where Chrome passes
its framework too. So no signing step on your side makes a stock CEF app
verified.

The routes to a verified host are a build of CEF patched to register its
framework's `.sig`, plus either castLabs' commercial VMP certification for
custom Chromium builds (castLabs' free EVS signing service covers its own
Electron builds only) or a licence agreement with Widevine
([widevine.com](https://www.widevine.com)). Both are outside what CefSwift
can do for you.

**Licensing.** The CDM is Google's proprietary software. Its `LICENSE`
reads: "You may not use, modify, sell, or otherwise distribute the Software
without a separate license agreement with Google." Copying it out of Google
Chrome, or bundling it, is distribution; letting Chromium's component
updater fetch it from Google on the user's Mac is the route that needs no
agreement. Pointing an app at the copy inside an installed Chrome gains
nothing either: it is the same CDM the component updater downloads (Chrome
157 and CEF 156 both use 4.10.3112.0), and the host is still unverified.
`.preinstalled(widevineDirectory:)` exists for apps that hold a Widevine
licence covering distribution.

**Signing.** The CDM runs in `<App> Helper.app` and is signed by Google's
team. Under the hardened runtime, library validation lets a process load
libraries from its own team only, so a team-signed helper refuses the CDM.
Add the `protectedMedia` capability to `cefapp.json`; it gives that helper
`com.apple.security.cs.disable-library-validation`. Ad hoc builds without
the hardened runtime need nothing. `CefRuntime.shared.capabilities.canLoadWidevine`
and `cef doctor` report the state. Chromium's sandbox, the mock keychain and
ad hoc signing do not affect Widevine.

### WebKit and FairPlay

FairPlay Streaming exists only in Apple's WebKit, the engine Safari uses.
CefSwift does not wrap it, but an app can show the pages that need it in a
`WKWebView` beside its Chromium pages: FairPlay in a `WKWebView` needs no
entitlement, licence or signing, and a page that identifies as Safari
(`applicationNameForUserAgent` ending `Version/<Safari's version>
Safari/605.1.15`) gets the service's Safari player. The same goes for
content in H.264 or AAC, which Chromium in CefSwift cannot decode.

The Browser example does this. Its `SystemEngine` target
([`Examples/Sources/SystemEngine`](../Examples/Sources/SystemEngine)) is a
small `WKWebView` wrapper written against CefKit's public API:

- `SystemPage.prefersSystemEngine(for:)` names the streaming hosts to
  hand over; the example's `page(_:decidePolicyFor:)` cancels such a
  navigation and opens the URL in a WebKit tab instead.
- Each `CefProfile` maps to a WebKit data store of its own (the default
  store for `.default`, an in-memory one when `isIncognito`, a persistent
  one derived from the profile's `id` otherwise), so WebKit keeps cookies
  and storage apart from Chromium's.
- `importCookies(from:for:)` copies the cookies `CefProfile.cookies(for:)`
  returns for one site into the WebKit store, carrying a sign-in over.
- `evaluateJavaScript` runs classic scripts and awaits promises, as
  `CefPage`'s does, and `CefUserScript`s become `WKUserScript`s.

The Browser example opens streaming services in WebKit tabs by itself
(Settings: "Play streaming services with WebKit"), marks them with a WebKit
badge in the address field, hands a tab back to Chromium when you follow a
link off the service, and has View › Open in WebKit for any page.

### Services

Status as of 2026-11-12, macOS 27.2.1. "Verified here" means tested on this
Mac without an account; signed-in playback could not be tested.

| Service or content | Chromium with Widevine | WebKit with FairPlay |
|---|---|---|
| Google's Widevine test stream (Shaka "Angel One", VP9) | Plays, licence granted (verified here) | — |
| Axinom's FairPlay test stream (H.264) | — | Plays, licence granted (verified here) |
| H.264 or AAC-only content, protected or not | Does not play: no codecs (verified here) | Plays (verified here) |
| Netflix | Refuses playback without VMP (verified by castLabs' and users' reports) | Player starts and is granted `com.apple.fps.3_0` (verified here); signed-in playback expected, unverified. Netflix lists Safari for up to 4K. |
| Hulu, Disney+, Max | Expected to refuse without VMP (reported, unverified here) | Expected to play as in Safari, unverified |
| Prime Video | Reported to fall back to SD without VMP, unverified here | Expected to play as in Safari, unverified |
| Apple TV (tv.apple.com) | Unverified | Expected to play as in Safari, unverified |
| Spotify web player | Expected to play, unverified | Expected to play, unverified |

macOS screenshots leave protected video out, so a captured frame of a
playing DRM video shows black or the page behind it.

**Other DRM.** FairPlay exists only in Apple's WebKit; Chromium on macOS has
no FairPlay. PlayReady exists only in Microsoft Edge and Chrome on Windows.
Firefox uses the same Widevine CDM, downloaded from Google under Mozilla's
own agreement; there is no other DRM a third-party macOS browser can adopt.

### System media decoders

`services.systemMediaDecoders = .audio` plays audio in codecs CEF's builds
leave out, with the decoders macOS ships: AAC (LC, HE-AAC, HE-AAC v2,
xHE-AAC), Apple Lossless, AC-3 and E-AC-3; `.video` adds clear H.264 and
HEVC (**Video**, below). It is experimental, off by default and app-wide. Decoding happens in CefSwift's media service, an XPC
service in the App Sandbox, which the `systemMediaDecoders` capability puts
in the bundle; without it the option does nothing and pages see what they
would without it (`CefRuntime.shared.capabilities.hasSystemMediaService`).

```swift
var configuration = CefRuntime.Configuration.chrome
configuration.services.systemMediaDecoders = .audio
```

```json
{ "capabilities": ["systemMediaDecoders"] }
```

**What plays.** Measured with CEF 158.0.6 on macOS 27.2.1, an Apple M2,
with local media made by AVFoundation and `afconvert`, in the Compat
example (`-features systemaudio`) and SelfTest's `systemMedia` group:

| Content | Plays | Notes |
|---|---|---|
| MSE `audio/mp4` with `mp4a.40.2` (AAC-LC), `mp4a.40.5` (HE-AAC) | Yes | Each 1-second fragment becomes one native append: one `updatestart`, `update`, `updateend`; `buffered` is one range. |
| MSE `mp4a.40.29`, `mp4a.40.42`, `mp4a.67`, `alac`, `ac-3`, `ec-3` | Supported | `isTypeSupported` is true. HE-AAC v2 and ALAC play as files (below); macOS has no AC-3, E-AC-3 or xHE-AAC encoder to make test media with, so those were not played. |
| `<audio>`/`<video>` with a same-origin `.m4a`, `.mp4` (audio only) or `.aac` (ADTS) | Yes | AAC-LC, HE-AAC, HE-AAC v2, 16- and 24-bit ALAC (lossless at its depth). `src` and `currentSrc` keep the page's address. Seeking lands where asked. `play()` called right after `src`, and `new Audio(url)` never put in the document, play once the shim has taken over. |
| 5.1 AAC | Yes | Each channel in its place, as FLAC orders them (L R C LFE Ls Rs); AAC stores 5.1 centre first. |
| `playbackRate` 0.5 and 2 | Yes | The element's clock runs at the rate asked (0.4998 and 2.004 measured). |
| The same, cross-origin with `crossorigin` and a CORS response | Yes | |
| Cross-origin media without CORS | No | Refused before any fetch, so nothing becomes readable that was not; the page gets Chromium's error. |
| H.264 or HEVC video, and MSE types that mix `avc1` with AAC | Only with `.video` | Without it, `isTypeSupported` and `canPlayType` stay false and `""`. With it, see **Video** below. |
| Encrypted media (EME) | Untouched | Clear Key and Widevine behave as without the option. |
| `MediaSource` in a worker (`MediaSourceHandle`) | No | Only documents' main worlds get the shim. |

**How it works.** A renderer demuxes what the page appends, or the file
an element could not play, and sends the packets with their times to the
browser process, which relays the bytes to the media service without
reading them. The service decodes them with AudioToolbox and returns FLAC
(verbatim, 16-bit, or 24-bit for deeper lossless sources) in fragmented
MP4, which the renderer appends to a native `audio/mp4; codecs="flac"`
`SourceBuffer` of the page's own `MediaSource`. The media element, its
clock, `buffered`, seeking, `playbackRate`, full screen and picture in
picture are Chromium's own. FLAC takes about twelve times AAC's bytes, so
the option raises Chromium's audio `SourceBuffer` limit to 96 MB
(`--mse-audio-buffer-size-limit-mb`), about 8 minutes of 48 kHz stereo. Playing a 30-second AAC file took 1.0 s of CPU every 15 s across the
app's processes and the service (median of three), against 0.99 s for the
same audio as a native FLAC file: within the noise of a shared machine.
[Architecture](architecture.md#page-facing-features) has the details.

**Why a service.** Chromium's sandbox keeps AudioToolbox's decoders out of
renderers (`AudioConverterNew` returns `'fmt?'`), and the browser process
runs outside any sandbox. So the page's audio is parsed and decoded in
`<App> Media.xpc`, signed with `com.apple.security.app-sandbox` and no
other entitlement: no network, no files outside its container, no devices.
One service process decodes for every page of the app; a crash in it fails
the appends waiting on it (the page sees a decode error) and the next
append starts it again.

**Video.** `.video` plays clear H.264 and HEVC. Chromium decodes
neither, so the media service decodes them with VideoToolbox, in
hardware, and the page gets the frames one of two ways:

- **Direct**, for a `<video>` without native controls: the decoded frames
  go to the element through a `MediaStreamTrackGenerator`, and a clock
  element of the shim's plays the sound and keeps the time; the page's
  element answers for it (`currentTime`, `paused`, `buffered`, `play()`,
  the media events).
- **VP9**, for an element with `controls` (a MediaStream's controls are a
  live stream's), and for a MediaSource page that asked about VP8, VP9 or
  AV1 first: the renderer encodes each frame again as VP9 with Chromium's
  encoder and appends that to a native `vp09` `SourceBuffer`, so the
  element, its clock, controls, full screen and picture in picture are
  Chromium's own. `CEFSWIFT_DIRECT_VIDEO=0` in the app's environment
  sends all video this way.

Either way page content above the video stays above it.

```swift
var configuration = CefRuntime.Configuration.chrome
configuration.services.systemMediaDecoders = [.audio, .video]
```

| Content | Plays | Notes |
|---|---|---|
| `<video>` with an `.mp4`, `.m4v` or `.mov` of H.264 (`avc1`, `avc3`) or HEVC (`hvc1`, `hev1`), with or without AAC | Yes | Under the origin rule above. Each frame shows the frame its clock is at; seeking lands on the frame asked for. Every track must be one the shim plays: a file whose sound is Opus, say, stays Chromium's and fails. |
| MSE `video/mp4` with H.264 or HEVC, one buffer each for video and audio (as YouTube's and DASH players do) | Yes | One native append per page append, as for audio. |
| MSE `video/mp4; codecs="avc1…, mp4a…"`, video and AAC in one buffer (as hls.js does for muxed fragmented MP4) | Yes | The native buffer is `vp09` and `flac` in one; the page sees one buffer. |
| A video codec with an audio codec Chromium plays in one type (`avc1, opus`) | No | Stays Chromium's. |
| Encrypted H.264 or HEVC (EME), FairPlay | No | FairPlay video stays in WebKit ([WebKit and FairPlay](#webkit-and-fairplay)). |

**What video costs.** Playing 1080p at 30 frames a second on an Apple
M2, with no frames dropped and, in most runs, every frame within 20 ms
of the sound,
took about 1.15 times the instructions of WebKit's processes and twice
their memory by the direct route, and about seven times their CPU and
three and a half times its memory by the VP9 route, whose picture is also
lossy a second time (0.1 bit a pixel a frame, 6 Mb/s at 1080p30); [design
notes](design-notes.md#frames-as-iosurfaces-measured) have the numbers. For long or high-resolution viewing, or on battery,
WebKit is the better engine for such a page (the Browser example's
WebKit tabs); `.video` is for pages that must stay in Chromium.

**What a page can observe of video.** `MediaSource.isTypeSupported` and
`canPlayType` answer yes for H.264 and HEVC; the `SourceBuffer` is
Chromium's own of type VP9 (its `videoTracks` and error messages say VP9);
by the direct route the media events are untrusted, `captureStream()` has
no audio track, and picture in picture's buttons act on the picture alone;
`MediaCapabilities.decodingInfo` reports such a configuration as not power
efficient; the first frame comes later than natively (0.2 to 0.3 s by the direct route, 0.5 to 0.8 s by VP9, with
the service running) and appends of video take as long as their encode.

**What a page can observe.** The replaced functions are native functions
that call the shim, so `Function.prototype.toString` prints `function
appendBuffer() { [native code] }` for them as for Chromium's, `name` and
`length` are the originals', and what they throw is what Chromium throws
(`TypeError: Illegal invocation`, `InvalidStateError`, with Chromium's
messages). The shim leaves no global. What still tells:

- The replaced members (`MediaSource.isTypeSupported`,
  `MediaSource.prototype.addSourceBuffer` and `endOfStream`,
  `SourceBuffer.prototype.appendBuffer`, `remove`, `abort`, `changeType`
  and the `updating`, `timestampOffset`, `appendWindowStart` and `mode`
  accessors, `HTMLMediaElement.prototype.canPlayType`, `play` and the
  `src` and `currentSrc` accessors, `MediaCapabilities.prototype.decodingInfo`,
  and `window.Audio`, so that an `Audio` element out of the document is
  watched from its creation) have an own `prototype` property and can be
  called with `new`, as CEF's native functions can; Chromium's cannot.
  `Audio()` without `new` returns an element instead of throwing. CEF 158
  offers no way to make a native function that is not a constructor.
- `canPlayType` and `isTypeSupported` answer yes for the system codecs,
  as Chrome does and CEF does not.
- A system-codec `SourceBuffer` is Chromium's own, of type FLAC: its
  `audioTracks` and an error's message name FLAC.
- Appends complete later than native ones (the first, which starts the
  service, took 4.6 s on a loaded machine; later one-second fragments took
  16 to 19 ms each on average),
  and the buffer holds the decoded audio's size.
- A media element whose file the shim plays fires no `error` for the
  native player's failure, plays from a `MediaSource` of the shim's, and
  an `abort` the shim fires for an append it cancels has `isTrusted`
  false.

### FairPlay in Chromium pages

CefProtectedMedia's `CefFairPlay` plays FairPlay Streaming audio in
Chromium pages of the origins an app lists, with AVFoundation, in
CefSwift's FairPlay service. It is experimental, off until installed, and
audio only; Spotify's web player is the first site. Add the
`CefProtectedMedia` product, list the `fairPlay` capability in
`cefapp.json`, and install it in the profiles whose pages may use it:

```swift
import CefProtectedMedia

let fairPlay = CefFairPlay(origins: CefFairPlay.spotify)
fairPlay.install(in: .default)
fairPlay.origins.insert("https://music.example")   // reaches open pages at once
```

```json
{ "capabilities": ["fairPlay"] }
```

**How it works.** For the listed origins, in top-level documents only, a
page script offers `com.apple.fps.1_0` (and `com.apple.fps`,
`com.apple.fps.3_0`) from `requestMediaKeySystemAccess`, keeps the
certificate the player gives its `MediaKeys`, and catches the HLS media
playlist the player gives the element, as a `data:` or `https` address.
The app checks the call and the playlist and hands both to
`<App> FairPlay.xpc`, which plays the stream with AVPlayer, serving the
playlist from memory, and an `AVContentKeySession`. Each key request
(SPC) reaches the page as its session's `message` event, the page's
license server answers, and the license (CKC) goes back through
`update`. The element then mirrors the service's player: `currentTime`,
`duration`, `paused`, `ended`, `readyState` and their events, and `play`,
`pause`, seeking, `volume`, `muted` and `playbackRate` go to the service.
Keys and decrypted audio never leave AVFoundation. The tab's mute
(`CefPage.isAudioMuted`) mutes the service's player, and
`page(_:didChangePlaying:)` on the delegate drives a playing indicator.

**What is checked.** The bridge exists only in documents of the listed
origins, and each call is checked again against the frame and origin the
browser process establishes from the frame's address: only the main frame
of a listed `https` origin, while `isEnabled`, may call. A playlist passes
`CefFairPlayPlaylist` only as a media playlist (no variants, which would
make AVFoundation load playlists the app has not seen) of at most 2 MB
whose segments and initialization map are `https` addresses with a host,
and whose keys are `skd://` or `https`. Certificates are limited to
64 KB, licenses to 256 KB. Anything refused gives the element a media
error (code 3) and calls `fairPlay(_:page:didFail:)`, so the app can show
the page in WebKit instead; the Browser example does
([WebKit and FairPlay](#webkit-and-fairplay)).

**Setting changes.** `origins` and `isEnabled` reach pages already open on
a listed origin at once: turned off, a page's next
`requestMediaKeySystemAccess` gets Chromium's own answer and playing
sessions stop. The page script itself reaches documents that load after an
origin is added.

**Measured.** With CEF 158.0.6 on macOS 27.2.1, an Apple M2, in the Compat
example (`-features fairplay`, the page's own origin listed), online: the
audio of Axinom's public FairPlay test vector
(`protected_hls_1080p_h264_singlekey`, SAMPLE-AES), handed to the element
as a `data:` playlist as Spotify's player does, went `loadstart`,
`encrypted`, a 6304-byte SPC from AVFoundation in the session's `message`,
Axinom's license server answering 200 with an 844-byte CKC,
`loadedmetadata`, `canplay` (`duration` 734.21), `play`, `waiting`,
`playing`, and `currentTime` advanced 2.0 s in 2 s; the delegate heard it
play. A playlist with a `file:` segment got media error 3 and the delegate
`refused("a segment that is not https: file:///etc/hosts")`. A page of an
origin without the module gets `NotSupportedError` and no bridge.
SelfTest's `fairPlay` group checks the same against
`https://cefswift.test`. Spotify needs an account, so playing a Spotify
track is unverified.

**What a page can observe.** On a listed origin: the `cefswiftFairPlay`
global (in same-origin subframes too, whose calls are refused), the replaced EME and media element members (JavaScript functions
there, not native ones), `MediaKeys` and sessions that are not Chromium's
objects, events the script dispatches (`isTrusted` false), and an element
whose own player stays empty. Other origins see none of it.

## Shipping updates with Sparkle

CefSwift has no updater of its own and does not depend on one.
[Sparkle 2](https://sparkle-project.org) updates a CefSwift app as it does
any Mac app. What differs is the size (Chromium's framework is most of the
app), the helper apps and Sparkle's own helpers, which must all carry the
app's signature, and notarization. The SparkleUpdates example
(`Examples/SparkleUpdates`, a package of its own) has one window, Check
for Updates… in the app menu, and `demo.sh`, which builds 1.0 and 1.1,
makes the appcast and installs the update from a local server.

**Add Sparkle** to the app's target, and give the bundle a feed and the
public half of an EdDSA key in cefapp.json's `infoPlist`:

```swift
// Package.swift (doc-samples: skip)
.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
// the app's target:
.product(name: "Sparkle", package: "Sparkle"),
```

```jsonc
// cefapp.json
"infoPlist": {
  "SUFeedURL": "https://example.com/myapp/appcast.xml",
  "SUPublicEDKey": "…the key generate_keys prints…",
  "SUEnableAutomaticChecks": true,
},
```

`cef bundle --info-plist <file>` adds a plist's keys on top, which is how
`demo.sh` gives each build its key and local feed. Start the updater in the
app's `init` (CefSwift has created the application by then) and put Check
for Updates… in the app menu:

```swift
// doc-samples: skip (needs the Sparkle package)
import Sparkle

let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
// In the app's commands:
CommandGroup(after: .appInfo) {
    Button("Check for Updates…") { updater.updater.checkForUpdates() }
}
```

**Keys.** Sparkle's tools come with the package, in
`.build/artifacts/sparkle/Sparkle/bin` once it is resolved.
`generate_keys` creates the key pair, keeps the private key in the login
keychain and prints the public one for `SUPublicEDKey`; `generate_keys -x
<file>` exports the private key for a release machine, which signs with
`generate_appcast --ed-key-file <file>`. One key signs every update the app
will ever accept: keep it out of the repository, and back it up, since an
app whose key is lost can only be updated by downloading it again. (The
demo makes a throwaway pair with CryptoKit for each run instead, so it
never touches the keychain; `generate_appcast` reading the keychain asks
for permission in a dialog.)

**Bundling and signing.** `cef bundle` copies `Sparkle.framework` into
`Contents/Frameworks` with the app's other libraries, from where SwiftPM
unpacked the binary target (`.build/artifacts`). The framework holds four
programs of its own (`Autoupdate`, `Updater.app`, `Installer.xpc` and
`Downloader.xpc`), which Sparkle's package signs ad hoc. `cef bundle`
signs each with the app's identity, the hardened runtime and the secure
timestamp, inside out and keeping the entitlements it was signed with
(less `com.apple.application-identifier`, which `Autoupdate` carries from
Sparkle's own build and which a team signature would need a provisioning
profile for), then the framework, then the app, as notarization requires
and as `codesign --deep` would not. The XPC services are used only by
sandboxed apps: Sparkle starts them only when the Info.plist asks for them
(`SUEnableInstallerLauncherService`, `SUEnableDownloaderService`), which a
CefSwift app, never sandboxed, does not. An Xcode target embeds and signs
Sparkle with Xcode's own Embed & Sign, as for any app.

**Notarizing.** Notarize each release as any other
([Distribution builds](bundling.md#distribution-builds-developer-id-notarized)).
`--notarize` staples the ticket and zips the stapled app again, so
`dist/MyApp.zip` is the update archive: a copy Sparkle installs carries
its ticket.

```sh
swift package --allow-writing-to-package-directory --allow-network-connections all \
    cef bundle --product MyApp --version 1.1 --build 12 \
    --sign "Developer ID Application: Example Corp (A1B2C3D4E5)" --notarize --keychain-profile notary
cp dist/MyApp.zip updates/MyApp-1.1.zip
```

`CFBundleVersion` (`--build`) is what Sparkle compares; raise it with
every release.

**The appcast and deltas.** Put each release's archive in one folder and
run `generate_appcast` on it: it writes `appcast.xml`, signs each archive
with the EdDSA key, and makes delta updates from earlier versions it
finds there (`--maximum-deltas`, five by default). Upload the archives,
the deltas and the appcast to the server `SUFeedURL` names, over HTTPS.

**What the demo shows.** `Examples/SparkleUpdates/demo.sh --unattended`,
with the Command Line Tools and signed ad hoc: 1.0 reads the appcast from
`127.0.0.1`, downloads the delta, verifies its EdDSA signature, installs
1.1 in place and relaunches it, about 5 seconds after launch, and the
installed app's signature verifies. Without `--unattended`, App menu ›
Check for Updates… offers 1.1 in Sparkle's own window. Two things are for
a local run only. The feed is plain HTTP, which the demo allows with
`NSAllowsLocalNetworking` in its Info.plist overlay; a real feed is HTTPS.
The builds are signed ad hoc, so each has a signature of its own:
`generate_appcast` warns that the two signing identities differ, and
Sparkle accepts the update on its EdDSA signature alone. A release signed
with one Developer ID passes both checks. The app installs without
notarization here because a copy built on this Mac carries no quarantine;
on any other Mac, Gatekeeper needs the notarized archive above.

**Sizes.** The SparkleUpdates example (English only) on CEF 158.0.6, signed
ad hoc, and the Browser example (every locale pack) on the same CEF:

| | SparkleUpdates | Browser |
|---|---|---|
| The app (`du`) | 303 MiB: Chromium's framework 288 MiB, Sparkle 2.8 MiB | 358 MiB: Chromium's framework 338 MiB |
| Its update archive (`ditto` zip) | 144.0 MB | 158.9 MB |
| A delta from 1.0 to 1.1 (`BinaryDelta`) | 3.5 KB (the version alone) | 26.7 KB (a change to the app's code) |

Chromium's framework is nearly all of every full download, and it changes
only when CEF does, so a delta between two releases on the same CEF
carries the app's code alone. A release that moves to a new CEF changes the
framework's 246 MB binary: `BinaryDelta` from CEF 156.0.31 to 158.0.6 did
not finish in 42 minutes on an 8 GB M2, so make deltas for such a release
on a bigger machine, or ship it as a full archive (`generate_appcast
--maximum-deltas 0`) and let the deltas resume at the next one.

## Footprint and launch time

Measured on an Apple M3 MacBook with 16 GB of memory, macOS 27.2.1, CEF
156.0.28, on 2026-11-12, with
[`Scripts/measure-footprint.py`](../Scripts/measure-footprint.py). Each
figure is the median of five runs that relaunch the app on an existing
profile and load a static local page. Memory is the physical footprint of
the app and every helper process, read five seconds after the page
finished loading; it is the figure Activity Monitor shows, not resident
size; 1 MB here is 2^20 bytes. Launch time runs from starting the
executable to the page's `page(_:didFinishLoadWithStatus:)`. These runs
predate the sandbox being on by default; it adds a few MB in the GPU and
network processes and some tens of milliseconds at launch
([design notes](design-notes.md#sandbox)).

| App | Processes | Memory | Launch |
|---|---|---|---|
| `CefWebView` with `.embedded` (the Minimal example) | 5 | 88 MB | 306 ms |
| The same with `processPolicy = .minimal` | 4 | 82 MB | 284 ms |
| Browser example, one tab (`.chrome` with its own name and scheme) | 7 | 166 MB | 551 ms |
| For comparison: a `WKWebView` app | 4 | 60 MB | 284 ms |
| For comparison: Chrome 157, empty profile, one tab | 12 | 286 MB | – |

Launch times vary by about 30 ms from run to run. The first launch after a
bundle is built or signed takes 2 to 3 s longer while macOS checks its signature. A first launch on
an empty profile measures within the same ranges, with up to 4 MB more
memory. The Browser example starts no service host at launch: its
bookmarks come from Chromium's `Bookmarks` file, and its history is read
when the menu bar opens. Measured on a build without the passkey and
Chromium-panel code, it uses:

| Browser example (`measure-services.py page`, median of 3) | Processes | Memory |
|---|---|---|
| At launch | 6 | 143 MB |
| After typing in the address field, bookmarking the page and opening the menu bar | 9 | 217 MB |
| 40 s later, once the hosts have closed | 6 | 157 MB |

In the Minimal example, the 88 MB divide into the app process (39 MB), the
GPU process (21 MB), the page's renderer (16 MB), and Chromium's network
(8 MB) and storage (6 MB) services.

### What every bundle does

`swift package cef bundle` links the framework into the helper processes and
the app executable, so dyld loads it at launch instead of CefKit loading it
with `dlopen`. That keeps about 12 MB of the framework's data as shared,
clean memory in each process instead of private memory
([architecture](architecture.md#loading-the-framework-at-launch);
[design notes](design-notes.md#loading-the-framework-at-launch) record the
measurement). The Xcode build phase links the helpers the same way; an
Xcode target's own executable is not linked to the framework and loads it
with `dlopen` ([bundling](bundling.md#xcode)).

### What the presets turn off

| | `Configuration()` | `.embedded` | `.chrome` |
|---|---|---|---|
| Background networking, sync, default apps, domain reliability | On | Off | On |
| Component updates (`services.componentUpdates`), Widevine (`services.protectedMedia`) | On | Off | On |
| Translation, preloading, hyperlink auditing, password saving, autofill | On | Off | On |
| Media Router (Cast), optimization hints, Autofill server predictions | On | Off | On |
| First-run and default-browser prompts | On | Off | Off |
| Spare renderer (`processPolicy`) | `.automatic` | `.onDemand` | `.automatic` |
| Session cookies across launches | Off | Off | On |
| Frames kept for hidden pages (`savedFrames`) | `.limited` | `.limited` | `.limited` |

Every configuration also turns off Chromium's sampling profiler
(`--disable-stack-profiler`), which builds without Google Chrome's
branding run in the browser and some helpers for metrics that CEF never
uploads, and turns on V8's limit-based memory reducer
(`V8Flag_memory_reducer_limit_based`), which collects a page's heap 8 s
after it loads instead of half a minute later, as Chrome for Testing
does. List either feature in `disabledFeatures` to undo it.

### Process policy

`processPolicy` decides how many helper processes Chromium keeps running:

```swift
var configuration = CefRuntime.Configuration.embedded
configuration.processPolicy = .minimal
```

| Policy | Saves | Costs |
|---|---|---|
| `.automatic` | – | Chromium keeps a spare renderer running for the next new site or page. |
| `.onDemand` | 1 process, 13 MB | A page from a site without a renderer, and each new page, waits for one to start: a navigation to a new site takes 52 ms instead of 14 ms (local server, median of 8). |
| `.minimal` | 2 processes, 19 MB | As `.onDemand`; and the network service runs in the app's process, so a crash in it ends the app instead of restarting the service, and code that parses network data shares the app's memory. |

The GPU process stays a process of its own in every policy, so that a GPU
driver crash cannot end the app. The
[design notes](design-notes.md#memory-settings-measured-and-not-used) list
the switches measured and not used.

`savedFrames` decides how many hidden pages keep their last frame in the
GPU process, so that selecting a tab again shows it at once. Each frame
holds the tiles its renderer drew, about a window's worth of pixels
(18 MiB for a 1200 × 1000 window at 2x). Every preset uses `.limited`, at
most 5 frames, the visible ones included, as Chrome ends up keeping;
`.automatic` is Chromium's own limit of up to 10 while memory is
plentiful. A tab hidden before the last four shows a frame or two later,
once its renderer has drawn again.

```swift
configuration.savedFrames = .automatic
```

### Tuning a browser

A browser's footprint is its tabs: each site gets a renderer, and a tab
in the background keeps its memory until it is discarded.
[Design notes](design-notes.md#a-cefswift-browser-beside-other-browsers)
measure the Browser example beside Chrome and Helium on an 8 GB M2; there:

- **Discard background tabs.** It is the one setting that changes the
  figure by more than a few percent: with 10 tabs, 691 MiB becomes
  356 MiB once `discard()` has freed the 9 background tabs, and with 16
  tabs, 919 MiB becomes 376 MiB, about 36 MiB a tab. Discard after a
  while hidden and when macOS reports memory pressure, as the Browser
  example's Memory Saver does ([Discarding pages](#discarding-pages));
  background tabs of Chromium's tabbed windows (`CefChromeWindow`) are
  `.hidden` and can be discarded.
- **`savedFrames`** decides how many hidden tabs keep their tiles in the
  GPU process: the default `.limited` held 207 MiB there with 16 tabs,
  Chromium's `.automatic` 298 MiB ([Process policy](#process-policy)).
- **`processPolicy`** saves a process or two, not tabs:
  `.onDemand` 11 MiB and one process with 1 tab, 38 MiB with 10;
  `.minimal` 20 MiB and two processes with 1 tab, 45 MiB with 10
  ([Process policy](#process-policy) lists what each costs). Launch time
  did not change measurably.
- **Idle CPU** with pages that run no timers: 0.5 % of one core with
  1 tab, 0.9 % with 16, against 1.2 % for Chrome with 16; most of it is
  the browser process. With `messageLoop = .external`, keep
  `energyPolicy.idleMessageLoopInterval` at its default: 30 looks a
  second instead cost the idle browser process about 0.5 % of a core.

## Known limits

- A request filter can rewrite a response's body
  (`.rewriteResponse(_:)`) but not its status or headers: CEF hands an
  embedder the response's headers read-only.
- The app's own requests through `CefProfile.data(for:)`, `bytes(for:)` and
  `download(for:to:)` do not reach a profile's request filter.
- A page in a window Chromium opens by itself gets its profile's scripts
  and bridges from its second document on; see
  [User scripts and style sheets](#user-scripts-and-style-sheets).
- Chrome style (`chrome://` pages, extensions, history, the password manager)
  exists only in `CefWindow`, `CefChromeWindow` and Chrome UI windows, a
  Chromium constraint on macOS. `CefWebView` uses the Alloy style.
- CEF 156 allows one Chrome-style browser view per window: a `CefWindow`
  holds one page, and Chromium counts it as a popup window of one tab,
  so `chrome.tabs` cannot group or move it. Tabs that are Chromium's own
  exist only in the windows Chromium draws itself (`CefChromeWindow`,
  `openChromeWindow`); with `CefWindow`, build tabs from native window
  tabs ([Tabs](#tabs)).
- CEF restores no tabs or windows at startup, after a quit or a crash;
  CefChromium's `previousSession` lets the app do it
  ([Restoring tabs and sessions](#restoring-tabs-and-sessions)).
- Only Chrome-style pages record history. Pages shown in a `CefWebView`
  do not appear in `profile.history`.
- `authenticationPrompt` applies to the whole app: Chromium's sign-in
  dialog and the delegate cannot be chosen per page. HTTP authentication
  requests without a page, such as a service worker's, are refused.
- Chromium's own Memory Saver never discards a page in a `CefWindow`,
  since each is the active tab of its own Chromium window; call
  `discard()` from your own policy instead. A `CefWebView` page loses its back/forward list
  when discarded, never reports `.exempt`, `.pictureInPicture` or
  `.connectedToDevice`, and Chromium tells tabs apart only by
  address and title, so Chrome-style tabs showing the same page under the
  same title cannot be discarded (`.unknown`) until one of them moves on.
- A picture an app takes of its own window (`CGWindowListCreateImage`)
  has no page Chromium draws itself (windowed views, `CefWindow`,
  `CefChromeWindow`): Chromium's GPU process draws those pages into the
  window through the remote Core Animation API, and such a picture leaves
  out what another process draws. The screen has them; a picture from
  `screencapture -l` or ScreenCaptureKit does too
  ([architecture](architecture.md#presenting-pages)).
- DevTools opens in a window of its own; there is no docked DevTools.
  Measured with CEF 156.0.28: `show_dev_tools` given a parent view (which
  makes the DevTools page Alloy style) logs `Alloy style is not
  supported for this browser` (`browser_host_create.cc`) and opens
  nothing, so DevTools cannot be embedded in an app's view.
- In offscreen pages, assistive apps can focus elements inside frames
  only by clicking text fields, and press them only while they are in
  view; elements of the main frame have no such limit. The scroll
  position of scrolling elements other than the document reaches the
  accessibility tree only when Chromium next resends them.
- Offscreen pages always use the Alloy style and cannot open native
  popup windows.
- CefChromium is bound to the pinned CEF. `CefAutocomplete` is
  experimental, and `CefBookmarks`, `CefHistory` and `CefAutocomplete`
  depend on Chromium-internal WebUI hosts, and `CefBookmarks` on the format
  of Chromium's `Bookmarks` file.
- CefChromium's `chromiumSurfacePolicy` and swipe navigation in `CefWindow`
  depend on Chromium's AppKit classes and the view class names its
  accessibility reports
  ([architecture](architecture.md#chromiums-appkit-classes)). If a
  CEF update renames them, surfaces show as Chromium draws them, where it
  puts them, with unknown ones reported as `.other`, and `CefWindow`s
  swipe as Chrome does, with its arrow, whatever the options say. Commands
  that open surfaces (`.find`, `.createQRCode`, …) still reach custom
  presenters. SelfTest fails on such an update.
- Passkeys answered by the app (`CefPasskeyController` with `.app`) are software keys the
  app keeps, not iCloud Keychain passkeys, and their attestation is
  "none". CEF offers no way to hand a request's options to
  AuthenticationServices and return its answer to the page, so iCloud
  Keychain passkeys are available only through Chromium's own
  authenticator (no controller, and the entitlement). The app's
  authenticator is a platform authenticator: a request that asks for a
  cross-platform one (`authenticatorAttachment: "cross-platform"`) waits
  until its timeout. Calls from cross-site iframes, which run in a
  DevTools target of their own, also wait until their timeout without
  reaching the delegate. The controller uses the page's DevTools `Debugger` and
  `WebAuthn` domains; do not use those domains yourself in such a page.
- A registration the app answers is saved to the store after the page
  receives its credential; the controller cannot withdraw it. A store that passes
  `checkAvailability()` and then fails to save leaves the site with a
  credential the app cannot use; `page(_:passkeyStoreDidFail:)` gets
  the unsaved passkey.
- Chromium's profile passkey authenticator (Touch ID, without a controller) is not
  available: CEF 158 compiles in Chromium's keychain access group,
  `.org.chromium.Chromium.webauthn`, with an empty team identifier, and
  macOS lets a signed app claim only groups its provisioning profile
  authorizes, which start with the team identifier.
- The App Sandbox is not supported with official CEF builds, so CefSwift
  apps do not ship in the Mac App Store: Chromium registers a Mach service
  the App Sandbox refuses ([bundling](bundling.md#app-sandbox)).
- Building without Xcode, with the Command Line Tools 27.2 and their
  macOS 27 SDK, `@State` in the app's own views does not compile: the SDK
  makes it a macro whose plugin only Xcode ships. CefSwift and its
  examples avoid it; an app builds against the tools' macOS 26 SDK or
  names the property wrapper through an alias
  ([bundling](bundling.md#without-xcode)). `@Entry` and `#Preview` need
  Xcode with every SDK.
- Chromium plays Widevine only as an unverified software (L3) client and
  has no H.264, HEVC or AAC, so Netflix-class services do not play in it;
  WebKit plays them with FairPlay, beside Chromium in the Browser example
  ([Playing streaming services](#playing-streaming-services)).
