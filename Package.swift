// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CefSwift",
    // The built-in sheets' strings are English, in each target's
    // Resources/en.lproj; another language is another .lproj beside it.
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CefKit", targets: ["CefKit"]),
        .library(name: "CefSwiftUI", targets: ["CefSwiftUI"]),
        .library(name: "CefPasskeys", targets: ["CefPasskeys"]),
        .library(name: "CefChromium", targets: ["CefChromium"]),
        .library(name: "CefProtectedMedia", targets: ["CefProtectedMedia"]),
        .plugin(name: "CefPlugin", targets: ["CefPlugin"]),
        // Assembles, signs and checks CEF app bundles: what the `cef` plugin
        // and the Xcode build phase (Scripts/xcode-embed.sh) both run.
        .executable(name: "cefswift", targets: ["cefswift"]),
        // The helper processes' executable and its startup library, which
        // `swift package cef bundle` and the Xcode build phase build and put
        // in the app bundle.
        .executable(name: "cefswift-helper", targets: ["CefHelper"]),
        .library(name: "cefswift_helper_startup", type: .dynamic, targets: ["CefHelperStartup"]),
        // The XPC service that decodes pages' audio with the system's
        // decoders, for apps with the `systemMediaDecoders` capability.
        .executable(name: "cefswift-media", targets: ["CefMediaService"]),
        // The XPC service that plays FairPlay audio for CefProtectedMedia,
        // for apps with the `fairPlay` capability.
        .executable(name: "cefswift-fairplay", targets: ["CefFairPlayService"]),
    ],
    targets: [
        // Vendored CEF C API headers + runtime dlopen/dlsym loader.
        .target(
            name: "CCef",
            exclude: [
                "LICENSE.CEF.txt",
                "include/include/base/internal/cef_color_id_macros.inc",
                "include/include/base/internal/README-TRANSFER.txt",
            ],
            publicHeadersPath: "include",
            cSettings: [.headerSearchPath("include")]
        ),
        // Reference counting and strings for CEF objects, shared by every
        // process: no Foundation, no AppKit.
        .target(
            name: "CefBase",
            dependencies: ["CCef"]
        ),
        // Renderer-side features (bridges, user scripts, evaluation) on the
        // V8 API, run by the helper processes. No Foundation, no AppKit.
        // The media shim's page script is generated from MediaShim/*.js by
        // Scripts/generate-media-shim.py into MediaShimScript.swift.
        .target(
            name: "CefRenderer",
            dependencies: ["CCef", "CefBase"],
            exclude: ["MediaShim"]
        ),
        // The system media decoders' XPC service (product cefswift-media),
        // which `cef bundle` puts in Contents/XPCServices with the App
        // Sandbox when an app lists the `systemMediaDecoders` capability.
        // Foundation, AudioToolbox and VideoToolbox; no CEF.
        .executableTarget(
            name: "CefMediaService",
            linkerSettings: [
                .linkedFramework("AudioToolbox"), .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"), .linkedFramework("CoreVideo"), .linkedFramework("IOSurface"),
            ]
        ),
        // Optional: FairPlay Streaming in Chromium pages of the origins an
        // app lists, played by the FairPlay service. On CefKit's public
        // bridge, user scripts and attachments.
        .target(
            name: "CefProtectedMedia",
            dependencies: ["CefKit"],
            resources: [.copy("Resources/fairplay.js")]
        ),
        // The FairPlay service (product cefswift-fairplay): AVPlayer and
        // AVContentKeySession in the App Sandbox. No CEF.
        .executableTarget(
            name: "CefFairPlayService",
            linkerSettings: [.linkedFramework("AVFoundation")]
        ),
        // The helper executable: a few lines calling CefRenderer.
        .executableTarget(
            name: "CefHelper",
            dependencies: ["CefRenderer"]
        ),
        // Seals the sandbox in a helper before the framework's code runs.
        .target(
            name: "CefHelperStartup"
        ),
        // Core Swift wrapper over the CEF C API, and the AppKit views that
        // host a browser (windowed and offscreen).
        .target(
            name: "CefKit",
            dependencies: ["CCef", "CefBase"],
            resources: [.process("Resources")],
            linkerSettings: [.linkedFramework("AppKit")]
        ),
        // Optional: WebAuthn answered by the app, or refused, instead of
        // Chromium. A CefPageAttachment over the DevTools protocol.
        .target(
            name: "CefPasskeys",
            dependencies: ["CefKit"],
            resources: [.process("Resources")]
        ),
        // Optional: Chromium's own browser features, bound to Chromium's
        // private WebUI interfaces and AppKit classes of the pinned CEF:
        // bookmarks, history and autocomplete through CefKit's internal
        // service hosts, and Chromium's surfaces (bubbles, find bar, status
        // bubble) in Chrome-style windows, with their SwiftUI glue.
        .target(
            name: "CefChromium",
            dependencies: ["CefKit", "CCef", "CefBase"]
        ),
        // SwiftUI integration: `CefWebView`, `CefSwiftApp` and modifiers,
        // built on CefKit's AppKit host views.
        .target(
            name: "CefSwiftUI",
            dependencies: ["CefKit"]
        ),
        // The bundling logic of `cefswift`: framework, helpers, Info.plists,
        // entitlements, signing, cef doctor. Foundation only.
        .target(
            name: "CefBundling"
        ),
        // Named as its product: Swift 6.1 looks a plugin's tool up by the
        // product name, later versions by either.
        .executableTarget(
            name: "cefswift",
            dependencies: ["CefBundling"],
            path: "Sources/CefSwiftTool"
        ),
        // `swift package cef <download|bundle|info|clean|doctor|package|notarize>`:
        // builds the product and the helper with SwiftPM and runs cefswift.
        .plugin(
            name: "CefPlugin",
            capability: .command(
                intent: .custom(
                    verb: "cef",
                    description: "Download the pinned CEF distribution and assemble runnable .app bundles"
                ),
                permissions: [
                    .writeToPackageDirectory(reason: "Cache CEF distributions in .cef/ and write .app bundles"),
                    .allowNetworkConnections(scope: .all(ports: []), reason: "Download CEF binaries from cef-builds.spotifycdn.com"),
                ]
            ),
            dependencies: ["cefswift"]
        ),
        // Loads the CEF framework for LoaderTests in a process of its own:
        // loading it swaps the default malloc zone, which traps a free on
        // another thread, and a test process has many.
        .executableTarget(
            name: "CefLoaderProbe",
            dependencies: ["CCef"],
            path: "Tests/CefLoaderProbe"
        ),
        .testTarget(
            name: "CefKitTests",
            dependencies: ["CefKit", "CefBase", "CefRenderer"]
        ),
        .testTarget(
            name: "CefBundlingTests",
            dependencies: ["CefBundling"]
        ),
        // An AppKit consumer: imports CefKit and AppKit only, without
        // `@testable`, to prove hosting a browser needs no SwiftUI.
        .testTarget(
            name: "CefKitAppKitTests",
            dependencies: ["CefKit"]
        ),
        .testTarget(
            name: "CefPasskeysTests",
            dependencies: ["CefPasskeys", "CefKit"]
        ),
        .testTarget(
            name: "CefChromiumTests",
            dependencies: ["CefChromium", "CefKit"]
        ),
        .testTarget(
            name: "CefMediaServiceTests",
            dependencies: ["CefMediaService"]
        ),
        .testTarget(
            name: "CefProtectedMediaTests",
            dependencies: ["CefProtectedMedia", "CefKit"]
        ),
    ],
    cLanguageStandard: .c11
)
