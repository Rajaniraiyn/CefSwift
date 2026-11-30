# CefSwift

Build your own Chromium browser for the Mac in Swift. No Chromium checkout,
no fork to rebase, no Electron.

[![Chromium](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fraw.githubusercontent.com%2FRajaniraiyn%2FCefSwift%2Fmain%2FCEF_VERSION.json&query=%24.chromium&label=Chromium&color=4285F4)](CEF_VERSION.json)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138)](https://swift.org)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000)](#requirements)
[![SwiftPM](https://img.shields.io/badge/SwiftPM-compatible-F05138)](#quick-start)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue)](LICENSE)

CefSwift is a Swift and SwiftUI binding for the official prebuilt
[Chromium Embedded Framework](https://github.com/chromiumembedded/cef)
(CEF). Chromium's tabs, profiles, extensions, bookmarks, history and
address-bar suggestions are Swift types; your app draws the interface.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/browser-hero-dark.png">
  <img alt="The Browser example: Chromium's tabs in a SwiftUI sidebar, Chromium's own chrome://extensions page with uBlock Origin Lite, and the extension's button in the SwiftUI toolbar" src="docs/images/browser-hero-light.png">
</picture>

**[Docs](https://rajaniraiyn.dev/CefSwift/)** ·
[Your first browser](https://rajaniraiyn.dev/CefSwift/start/first-browser) ·
[Examples](Examples/README.md) ·
[Known limits](https://rajaniraiyn.dev/CefSwift/reference/known-limits)

## Quick start

A working browser (tab rail, address bar, bookmarks, history, extensions,
downloads, find bar, tab discarding) in two commands:

```sh
curl -fsSL https://raw.githubusercontent.com/Rajaniraiyn/CefSwift/main/Scripts/new-app.sh \
    | sh -s -- MyBrowser --template browser
cd MyBrowser && swift package --allow-writing-to-package-directory --allow-network-connections all \
    cef bundle --product MyBrowser && open dist/MyBrowser.app
```

`--template app` gives an app shell of web pages, `minimal` one web view,
and `--xcode` an Xcode project too. The Command Line Tools are enough;
Xcode is optional.

## Build a browser

Chromium's own tabbed window, with Chrome's tab strip covered by a SwiftUI
one. The tabs are Chromium's, so ⌘T, ⌘⇧T, extensions and dragging a tab
out work as in Chrome:

```swift
import CefChromium
import CefSwiftUI
import SwiftUI

@main
struct MyBrowser: CefSwiftApp {
    static var runtimeConfiguration: CefRuntime.Configuration { .chrome }
    @NSApplicationDelegateAdaptor private var delegate: Launcher
    var body: some Scene { Settings { EmptyView() }.defaultLaunchBehavior(.suppressed) }  // macOS 15
}

@MainActor final class Launcher: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        CefProfile.default.tabs.onWindowOpened = { window in
            window.showsChromeUI = false
            window.setTopBar { TabRail(window: window) }
        }
        Task { try await CefChromeWindow.open(url: URL(string: "https://swift.org")!) }
    }
}

struct TabRail: View {
    let window: CefChromeWindow
    var body: some View {
        HStack {
            ForEach(window.tabs) { tab in
                Button(tab.title) { Task { try await tab.select() } }.bold(tab.isActive)
            }
        }
        .padding(.leading, 80)
    }
}
```

Embedding a page in your own app is one view:

```swift
CefWebView(url: URL(string: "https://example.com")!)
```

## What you get

- **Chromium's tabs and groups** under your own SwiftUI tab strip, across or down the side
- **Chrome extensions and the Web Store**, `chrome://` pages, bookmarks, history and address-bar suggestions, called through Chromium's own services
- **Passkeys, profiles, private windows, tab discarding**; downloads, find bar, popups and permission prompts with Chromium's UI or yours
- **H.264, HEVC and AAC** through macOS's decoders in a sandboxed service; FairPlay audio (experimental)
- **Embedding**: `CefWebView` windowed or offscreen, a typed JavaScript bridge, custom schemes, request filters, the DevTools Protocol
- **Bundling and signing** with one command, from SwiftPM or Xcode

Each item is a page on the [docs site](https://rajaniraiyn.dev/CefSwift/).

## Against Chrome

The Browser example and Chrome for Testing 158, same pages, on an M2
(2026-11-29, CEF 158.0.6; method and raw data in the
[design notes](docs/design-notes.md#launch-and-the-gpu-process-like-with-like)):

| | CefSwift | Chrome |
|---|---|---|
| Memory, 1 tab | 228 MiB | 283 MiB |
| Memory, 16 tabs | 842 MiB | 1,096 MiB |
| 16 tabs, background tabs discarded | 282 MiB | 921 MiB |
| Idle CPU, all processes | 0.53 % | 1.29 % |
| Relaunch to first paint | 506 ms | 587 ms |

Chrome's browser process still uses less CPU while pages change
constantly (17 % of a core against 22 %).

## Add it to an app

Add `.package(url: "https://github.com/Rajaniraiyn/CefSwift", .upToNextMinor(from: "0.3.0"))`
to `Package.swift`, or the same URL in Xcode's Add Package Dependencies.
Depend on `CefSwiftUI` (or `CefKit` for AppKit alone), add `CefChromium`
for browser features, and replace `App` with `CefSwiftApp`. Chromium runs
only from an app bundle, so build with `swift package cef bundle` rather
than `swift run`. [Install](https://rajaniraiyn.dev/CefSwift/start/install)
covers SwiftPM and Xcode step by step.

With a coding agent, `npx skills add Rajaniraiyn/CefSwift` installs the
`cefswift` and `build-a-browser` skills.

## Requirements

- macOS 14 or later (the examples need 15), Apple silicon or Intel
- Swift 6: the Command Line Tools, or Xcode 16 or later
- Not for the Mac App Store: official CEF builds don't run under the App
  Sandbox ([why](docs/bundling.md#app-sandbox))

CefSwift is pre-1.0, so depend on one minor version. CEF is pinned in
`CEF_VERSION.json` and moved to each stable release by
[automation](docs/automation.md).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) (contributions need the [CLA](CLA.md))
and [AGENTS.md](AGENTS.md). Built something with CefSwift? Add it to the
[showcase](docs/showcase.md).

## License

MIT. See [LICENSE](LICENSE). CEF and Chromium keep their own licenses ([NOTICE](NOTICE)).
