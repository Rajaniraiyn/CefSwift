# Examples

Five apps built on CefSwift (Browser, Gallery, Minimal, Compat, SelfTest),
the Browser's WebKit library (`SystemEngine`) and an Xcode project share a
package that depends on the checkout above it. A Sparkle example has a
package of its own ([SparkleUpdates](#sparkleupdates)). They need macOS 15.
Bundle and run one from the repository root:

```sh
swift package --package-path Examples \
    --allow-writing-to-package-directory --allow-network-connections all \
    cef bundle --product Browser
open Examples/dist/Browser.app
```

## Browser

A tabbed browser (`Sources/Browser`), composed of features on a small
core. Each feature is a folder of `Features/` written against CefSwift's
public API; CefSwift itself has no notion of a browser. Its windows and
tabs are Chromium's own (`CefChromeWindow`), so extensions' `chrome.tabs`,
tab groups, recently closed tabs and moving tabs between windows work as in
Chrome, under the browser's own tab rail and toolbar.

**The core** (`Core/`) is what every feature relies on:

- `BrowserController`: the windows, Chromium's tabbed windows of the
  default profile and of the private session (`CefChromeWindow`). It keeps
  no list of tabs: it reads them from `CefTabs`. It opens windows and
  tabs (`openTab` with the features' configuration), turns rail gestures
  into Chromium commands (select, ⌘/⇧-select, drop, drag out to a new
  window), and is every tab's `CefPageDelegate`, handing navigation and
  permission decisions to the features; tabs Chromium opens itself get it
  through `CefRuntime.onPageCreated`. Popups (`window.open` with
  features) are Chromium's own popup windows, which show the site's
  address.
- `BrowserWindow`: dresses each window. The browser's top bar (the
  `TabRail` beside the window buttons, and the toolbar, bound to the active
  tab) or, with View › Tabs at the Side, a sidebar covers Chrome's tab
  strip and toolbar (`showsChromeUI = false`); the features' views go over
  the active tab's page.
- `TabRail/`: the tab rail, a view of `CefChromeWindow.tabs` and `groups`
  across the top or down the side (one model, two layouts): favicons,
  titles, sound, muted, asleep and private indicators, close buttons,
  pinned tabs compact, groups as coloured chips that collapse, menus for
  tabs and groups, dragging within and between windows and out to a new
  one, keyboard commands (⌘T ⌘W ⌘⇧T ⌘1–9 ⌃Tab ⌃⇧Tab ⌘⌥←/→ ⌘⇧[ ]), overflow
  that shrinks then scrolls, VoiceOver labels and actions, Reduce Motion.
  `TabRailLogic` is its arithmetic (widths, drop targets, keyboard), unit
  tested. Collapsing a group is the rail's own when Chromium cannot
  (`CefTabGroup.setCollapsed` throws `.unsupported`).
- `BrowserFeature`: the points a feature plugs into, each with a default
  that does nothing.
- `BrowserScene`: the Settings window and the menu bar, filled with the
  features' rows and commands; the example's runtime configuration
  (`CefRuntime.Configuration.browser`: the library's `.chrome` under the
  example's name, with its scheme).
- Reopening what closed: File › Reopen Closed Tab (⌘⇧T) and File ›
  Recently Closed, tabs and whole windows (with their tab counts), each
  reopened as Chromium closed it (`CefTabs.reopen`); Settings › On
  startup reopens the windows from last time after a quit; after a crash,
  a small prompt under the toolbar offers to (`previousSession`,
  `RestorePrompt`).
- Back and forward, File › New Tab and New Window, the tab commands, and
  the View menu's reload, zoom and Developer Tools; what typed text
  means (`TypedAddress`: an address, or a search); the `browser://` scheme
  features serve their pages from (`BrowserPages`); and the launch
  arguments (`LaunchOptions`).

**The features**, listed one per line in `BrowserApp.swift`:

| Feature | What it adds | Built on |
|---|---|---|
| `AddressBar` | The address field: the site, load progress, editing with ranked suggestions (↑ ↓ choose, Return opens, Esc closes) and inline completion; File › Open Location | `CefAutocomplete` |
| `PrivateTabs` | File › New Private Window, a Chromium window on the incognito profile; the field's "Private" badge | `CefProfile.incognito()`, `CefChromeWindow` |
| `PageInfo` | The field's security badge and page info (connection, certificate, site permissions); the sheet asking whether a site may use the camera, location and the like | `CefSiteSettings`, `CefConnectionSecurity` |
| `Bookmarks` | The star in the field (⌘D) and the Bookmarks menu | `CefBookmarks` |
| `History` | The History menu: back, forward and the latest pages | `CefHistory` |
| `StartPage` | `browser://start/`, which new tabs open: frequently visited sites and recent bookmarks | `CefSchemeHandler`, `CefBridge`, `topSites()` |
| `FindBar` | Edit › Find (⌘F): a bar along the top of the page, in place of Chromium's, a search per tab | `CefChromeWindow.setFindBar`, `CefFindSession` |
| `StatusBubble` | The hovered link's address over the page, in place of Chromium's | `statusText`, `showsChromiumStatusBubble`, `setPageOverlay` |
| `SwipeIndicator` | The browser's own back and forward swipe indicator | `navigationGestureProgress`, `pageOverlay` |
| `Appearance` | Settings › Appearance, for the windows and the pages | `CefProfile.setColorScheme` |
| `Downloads` | A toolbar button listing downloads | `CefPage.downloads` |
| `Extensions` | Pinned extension actions in the toolbar and a menu of the rest; each action's popup page under its button, in a small Chrome-style window of its own (Chromium opens action popups only from its own toolbar); a Manage Extensions window that lists, turns on and off, removes and loads extensions and opens the Chrome Web Store | `CefExtensions` |
| `TabDiscarding` | Memory Saver: background tabs put to sleep after a while or under memory pressure; Settings › Put tabs to sleep; a button that wakes them. Background tabs are Chromium's real background tabs, so Chromium's own discarding applies to them too | `discard()`, `lifecycle` |
| `ChromiumPanels` | QR code and Share buttons and View › Cast: Chromium's bubbles under the buttons, or the browser's own QR code and Cast panels (Settings, `-customChromiumPanels YES`) | `chromiumSurfaceAnchor`, `CefChromeWindow.setCustomPresentation`, `CefMediaRouter` |
| `ChromiumPages` | `chrome://settings` without what does nothing in an embedded Chromium, an About page of the browser's own, and a Browser menu of Chromium's pages | `CefUserScript.styleSheet`, navigation policy |
| `Playground` | `browser://playground/` (Help › Playground): popups, a download, a page that asks before leaving, an unreachable site, Widevine and FairPlay test streams | `CefSchemeHandler` |
| `WebKitTabs` | Streaming services (Netflix, Disney+ and others) in windows shown by the system's WebKit, which plays FairPlay; View › Open in WebKit, and "Open in Chromium" back. A WebKit page is not a Chromium tab: it opens in its own window beside the browser window, with no entry in the rail, no tab groups and no place in Recently Closed; the menus that navigate reach it while it is in front | `Sources/SystemEngine` |
| `Passkeys` | Passkeys answered by Chromium or by the browser itself, and the saved passkeys, in Settings | `CefPasskeyController` |
| `TaskManager` | Window › Task Manager | `CefTaskManager` |
| `SingleInstance` | Launching the app again opens a tab, or one for each URL or file passed | `CefRuntime.onRelaunch` |

`Sources/SystemEngine` (`SystemPage`, `SystemWebView`) is a small
`WKWebView` wrapper on CefKit's public API, for pages that need FairPlay or
H.264 and AAC, which Chromium in CefSwift does not have.

### Adding or removing a feature

A feature is a type conforming to `BrowserFeature` that implements only
the points it uses (`Core/BrowserFeature.swift`): `start(_:)` once
Chromium runs; `configure(_:)` for each new tab's
`CefPage.Configuration`; `windowDidOpen(_:)` for each tab and popup
window; `decidePolicy(for:in:)` and `decidePermission(for:in:)`, which
return `nil` to leave the decision to the features after it; and views and
commands: `commands(for:)`, `settings`, `toolbarItems(_:for:)` and
`pageOverlay(for:)`. `FindBar` is a whole feature:

```swift
struct FindBar: BrowserFeature {
    func windowDidOpen(_ window: CefChromeWindow) {
        window.setFindBar { session in Bar(session: session) }
    }

    func commands(for controller: BrowserController) -> some Commands {
        CommandGroup(after: .textEditing) {
            Button("Find…") { controller.current?.execute(.find) }.keyboardShortcut("f")
        }
    }

    private struct Bar: View { … }
}
```

Add a folder for it under `Features/` and a line to `BrowserApp.features`;
the order of the lines is the order of the toolbar items, menu commands and
settings. Toolbar and overlay views can read the `BrowserController` from
the environment. To remove a feature, delete its line and its folder (and
its tests, for `TabDiscarding`). The address field shows the other
features' `.addressField…` items, so without `AddressBar` they have
nowhere to appear; without `StartPage`, new tabs open `about:blank`.

## Gallery

30 small examples (`Sources/Gallery`), each showing one capability in one
file of SwiftUI and CefSwift code you can copy: `Demos/<Name>Demo.swift`.
The sidebar groups them and launches each; the detail shows the running
demo, what it shows, and its file.

- **Web Views**: observable state and awaited loads; offscreen rendering
  under SwiftUI; windowed and offscreen pages under animations and
  transforms (`AnimationDemo`); swipe navigation with the app's own
  indicator; `CefWindowedPageView` in an `NSViewRepresentable`, without
  CefSwiftUI.
- **Page**: find in page (`CefFindSession`); the context menu; PDF and
  printing; DevTools and the DevTools Protocol.
- **JavaScript**: `evaluateJavaScript`; a typed `CefBridge` both ways;
  user scripts and style sheets; frames.
- **Content and Network**: a custom scheme serving the app's resources;
  requests through Chromium's network stack; profiles and cookies;
  permissions and site settings; downloads.
- **Chrome-Style Windows**: a `CefWindow` with a SwiftUI toolbar; Chromium's
  find bar, status bubble and QR code bubble replaced with SwiftUI;
  Chromium's own tabs listed and driven from SwiftUI, with the window's own
  bar over Chrome's (`TabStripDemo`, a "tab overview"); and an app shell
  whose sections are Chromium tabs with no tab interface at all
  (`AppShellDemo`).
- **Runtime**: the task manager; discarding and restoring; the media
  router's devices.
- **Chromium Data** (`CefChromium`): bookmarks, history, address
  suggestions, and the profile's extensions.
- **Passkeys** (`CefPasskeys`): passkeys answered from an in-memory store.

Every demo works offline. Pages come from a `gallery://` scheme handler,
and those that need real HTTP (cookies, permissions, passkeys, downloads,
requests) from a small server on `localhost` (`Support/`). The one runtime
configuration is the `.chrome` preset with offscreen rendering on, as
Chrome-style windows, Chromium's data and the media router need, and a
mock keychain, so no keychain prompt appears.

To add a demo, write a type that conforms to `Demo` (title, summary,
symbol, category, `makeView()`) in `Demos/`, and list it in `Demos.all`.

`-smoke` (or `GALLERY_SMOKE=1`) opens every demo in turn, waits until it
reports ready (its pages loaded, or its own work done), prints
`PASS <demo>` or `FAIL <demo> — <reason>` and a `SUMMARY` line, and quits
with the number of failures as its exit status. A demo also fails if it
leaves a page or window open. `GALLERY_SMOKE_ONLY=BridgeDemo,RequestsDemo`
runs only those. It keeps Chromium's data in a temporary directory.

## Minimal

The smallest CefSwift app (`Sources/Minimal`): one window with one
`CefWebView`, on the `.embedded` configuration. `-url <address>` shows
another page, `-cacheDirectory <path>` keeps Chromium's data there,
`-sandbox NO` runs its helpers outside Chromium's sandbox,
`-processPolicy automatic|onDemand|minimal` chooses a
`CefRuntime.ProcessPolicy`, and `-protectedMedia YES` lets Chromium fetch
Widevine.

## SparkleUpdates

Updates with [Sparkle 2](https://sparkle-project.org), in a package of its
own (`SparkleUpdates/`) so that nothing else here depends on Sparkle: one
window with one `CefWebView` showing the app's version, and Check for
Updates… in the app menu. The updater starts only when the Info.plist has
a public EdDSA key (`SUPublicEDKey`), so a plain bundle never asks the
network.

```sh
cd Examples/SparkleUpdates
swift package --allow-writing-to-package-directory --allow-network-connections all \
    cef bundle --product SparkleExample
./demo.sh               # 1.0 opens; App menu › Check for Updates… installs 1.1
./demo.sh --unattended  # the same with no clicks: checks the installed version
```

`demo.sh` makes a throwaway EdDSA key pair (in `.build/demo`, never the
keychain), bundles 1.0 and 1.1 with the key and a feed on `127.0.0.1`
(`--info-plist`), runs Sparkle's `generate_appcast` over both archives
(which signs them and makes the delta), serves the folder and opens 1.0.
`--unattended` launches 1.0 with `-installUpdateNow YES`, which downloads
and installs the update as soon as it finds it, then checks that 1.1 is
installed and its signature valid.
[Shipping updates with Sparkle](../docs/guide.md#shipping-updates-with-sparkle)
covers a real release.

## Compat

One page in one kind of host with chosen CefSwift features on
(`Sources/Compat`), for the web-compatibility matrix that
`Scripts/compat-matrix.py` runs: what pages can observe about each host
and feature, next to stock Google Chrome. `-host window|windowed|offscreen`
picks a `CefWindow` or a view, `-preset default|chrome|embedded`
the configuration, and `-features` a comma-separated list of `devtools`,
`runtime`, `page`, `bridge`, `userscript`, `evaluate`,
`passkeys` and `accessibility`. `-script <file.js>` evaluates a script in
the page when the time is up and prints its result, for pages that need a
step first: `Scripts/compat/google-signin.js` types an address into
Google's sign-in form ([Google sign-in](../docs/guide.md#google-sign-in)).
The script's documentation lists the rest.

```sh
swift package --package-path Examples --allow-writing-to-package-directory \
    --allow-network-connections all cef bundle --product Compat
Scripts/compat-matrix.py probe --out /tmp/compat
Scripts/compat-matrix.py table --out /tmp/compat
```

## SelfTest

End-to-end checks against the real Chromium runtime (`Sources/SelfTest`):
the app (`SelfTest`), its harness (`SelfTestKit`), and the checks in a
module per area, which a release build compiles in parallel.
It prints one line per check, quits through `cef_shutdown()`, and exits with
the number of failures. CI runs it; [CONTRIBUTING](../CONTRIBUTING.md#verify-with-selftest)
describes running it locally.

`SELFTEST_ONLY=<group>[,<group>…]` runs only the named groups of checks
(`SelfTest.checkGroups` lists them), such as `SELFTEST_ONLY=passkeys`.
`SELFTEST_ONLY=accessibility` runs only the offscreen accessibility
checks, and adds `NOTE` lines measuring a large page's load with and
without the tree. `SELFTEST_ONLY=accessibility-external` instead shows the
accessibility test page without reading it, prints `READY <pid>`, and
waits `SELFTEST_AX_HOLD` seconds (15 by default) for a separate process to
read it through the `AXUIElement` API, which needs that process to have
Accessibility permission. `SELFTEST_ISOLATED`, `SELFTEST_STRICT` and
`SELFTEST_JSON` are described in
[CONTRIBUTING](../CONTRIBUTING.md#verify-with-selftest).

## Launch arguments

Browser and Gallery can start in a given state, for trying things out and
for automated screenshots. Arguments are read as user defaults
(`-key value`).

```sh
# Gallery: open a demo, by the name of its type.
Examples/dist/Gallery.app/Contents/MacOS/Gallery -demo BridgeDemo

# Gallery: open every demo in turn; the exit status is the number of failures.
Examples/dist/Gallery.app/Contents/MacOS/Gallery -smoke

# Gallery: play the Animation demo's scenes, save pictures of the window
# during them into the directory, then quit.
Examples/dist/Gallery.app/Contents/MacOS/Gallery -animationShots /tmp/shots

# Browser: open tabs, run JavaScript in the last one once it has loaded,
# start editing the address, and force an appearance.
Examples/dist/Browser.app/Contents/MacOS/Browser \
    -urls "https://swift.org browser://playground/" \
    -evaluate "openPopup()" -focusAddressBar YES -appearance dark

# Browser: a private tab with "swift" typed into the address field, which
# shows its suggestions. Without -urls, tabs open the start page.
Examples/dist/Browser.app/Contents/MacOS/Browser -private YES -addressBarText swift
```

| Browser argument | Effect |
|---|---|
| `-urls "<url> <url> …"` | Opens each as a tab. |
| `-evaluate "<script>"` | Runs JavaScript in the last tab once it has loaded. |
| `-focusAddressBar YES` | Starts with the address field editing. |
| `-addressBarText <text>` | Starts editing with that text typed. |
| `-private YES` | Opens the tabs in a private window. |
| `-tabsAtTheSide YES` | Puts the tab rail down the side. |
| `-customChromiumPanels YES` | The browser's own QR code and Cast panels in place of Chromium's bubbles. |
| `-restoresWindowsOnLaunch YES` | Settings › On startup › Reopen windows from last time. |
| `-railScreenshots <directory>` | Opens tabs, pins, groups and overflows them, saves a PNG of the browser's window, page included, in each state (light, dark, side), then quits. The pictures are of the app's own window (`CGWindowListCreateImage`), which needs no screen-recording permission. |
| `-screenshot <file.png>` | Once the tabs from `-urls` have loaded, saves a PNG of the browser's window, page included, the same way, then quits. The last tab is the one in front. |
| `-appearance light\|dark\|system` | Overrides the appearance setting. |
| `-showTaskManager YES` | Opens the Task Manager window. |
| `-showPageInfo YES` | Opens the page info of the first secure page shown. |
| `-cacheDirectory <path>` | Keeps Chromium's data there instead of in Application Support. |
| `-processPolicy onDemand\|minimal` | Chooses a `CefRuntime.ProcessPolicy` instead of the `.chrome` preset's `.automatic`. |
| `-messageLoop external` | Runs Chromium's work through CEF's external message pump instead of Chromium's own loop, for measuring it. |

Minimal and Browser also take `-benchmark YES`: the app prints
`cefswift-benchmark loaded <seconds since 1970>` when its first page
finishes loading, and quits when standard input closes.
[`Scripts/measure-footprint.py`](../Scripts/measure-footprint.py) uses it to
measure launch time, process count and memory:

```sh
Scripts/measure-footprint.py Examples/dist/Minimal.app
Scripts/measure-footprint.py Examples/dist/Browser.app -- --js-flags=--lite-mode
```

The Browser also reads commands on standard input: `use` types in the
address field, bookmarks the page and opens the menu bar
(`Scripts/measure-services.py`), and `discard` calls `discard()` on every
tab but the one in front of each window and prints `cefswift-benchmark
discarded <count> of <background tabs>` with the tabs' lifecycles and
each refusal ([`Scripts/bench/bench.py`](../Scripts/bench/bench.py)).

Cocoa reads a value that starts with `(` as a list, so prefix such a script
with `void `.

## Xcode

`Xcode/XcodeExample.xcodeproj` is a SwiftUI app built by Xcode rather than
SwiftPM: one `CefWebView`, as in Minimal. It depends on the CefSwift
checkout as a local package and is set up as
[the README](../README.md#with-xcode) describes: App Sandbox off,
[`CefSwift.xcconfig`](Xcode/CefSwift.xcconfig) as the target's
configuration file, and the CefSwift Run Script phase. It signs ad hoc
("Sign to Run Locally"), so it builds without a team.

Open it in Xcode and Run, or build, run, archive and export it from the
command line:

```sh
Scripts/check-xcode-example.sh
```

The script builds Debug and Release with `xcodebuild`, archives and exports
the app (`ExportOptions.plist`, method `mac-application`, which copies the
app as it is signed), launches each with `-smoke YES` (load the page, print
`PASS loaded …`, quit), and runs `cef doctor` on the exported app. It keeps
its derived data in `Examples/Xcode/build`; delete it afterwards.
