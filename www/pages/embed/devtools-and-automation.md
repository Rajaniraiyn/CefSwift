---
title: "DevTools and automation"
description: "Input events for any page, the DevTools window, the DevTools Protocol in-process, and what a page can tell about CefSwift."
---

```swift
try await page.devTools.send("Emulation.setDeviceMetricsOverride",
    ["width": 390, "height": 844, "deviceScaleFactor": 3, "mobile": true])
page.showDevTools()
```

Gallery: [`DevToolsDemo`](https://github.com/Rajaniraiyn/CefSwift/blob/main/Examples/Sources/Gallery/Demos/DevToolsDemo.swift), [`InputEventsDemo`](https://github.com/Rajaniraiyn/CefSwift/blob/main/Examples/Sources/Gallery/Demos/InputEventsDemo.swift).

<!-- section docs/guide.md#input-events -->

<!-- section docs/design-notes.md#portable-input-events-measured -->

<!-- section docs/guide.md#devtools -->

<!-- section docs/guide.md#compatibility-with-bot-protection -->
