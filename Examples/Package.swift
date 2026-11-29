// swift-tools-version: 6.0
import PackageDescription

// What every module of SelfTest's checks builds on.
let selfTestDependencies: [Target.Dependency] = [
    "SelfTestKit",
    .product(name: "CefSwiftUI", package: "CefSwift"),
    .product(name: "CefChromium", package: "CefSwift"),
]

let package = Package(
    name: "CefSwiftExamples",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(name: "CefSwift", path: ".."),
    ],
    targets: [
        // A complete tabbed browser: Chrome-style windows, SwiftUI toolbar,
        // composed of features (Sources/Browser/Features) on a small core.
        .executableTarget(
            name: "Browser",
            dependencies: [
                .product(name: "CefSwiftUI", package: "CefSwift"),
                .product(name: "CefChromium", package: "CefSwift"),
                .product(name: "CefPasskeys", package: "CefSwift"),
                .product(name: "CefProtectedMedia", package: "CefSwift"),
                "SystemEngine",
                "OwnWindowCapture",
            ],
            exclude: ["cefapp.json", "Browser.entitlements", "Browser-Distribution.entitlements"]
        ),
        // Pictures of the app's own windows as the screen shows them
        // (ScreenCaptureKit, Screen Recording permission), for the
        // examples' screenshots and SelfTest's on-screen checks.
        .target(name: "OwnWindowCapture"),
        // The Browser example's WebKit tabs (SystemPage, SystemWebView):
        // pages in the system's WKWebView, which plays H.264/AAC and
        // FairPlay content Chromium in CefSwift does not. Not CEF; shows
        // how an app puts WebKit beside CefKit with its public API.
        .target(
            name: "SystemEngine",
            dependencies: [.product(name: "CefKit", package: "CefSwift")]
        ),
        // A library of small examples, one capability each, in one SwiftUI
        // app; `Gallery -smoke` opens each in turn.
        .executableTarget(
            name: "Gallery",
            dependencies: [
                .product(name: "CefKit", package: "CefSwift"),
                .product(name: "CefSwiftUI", package: "CefSwift"),
                .product(name: "CefChromium", package: "CefSwift"),
                .product(name: "CefPasskeys", package: "CefSwift"),
                .product(name: "CefProtectedMedia", package: "CefSwift"),
                "OwnWindowCapture",
            ],
            exclude: ["cefapp.json"],
            resources: [.copy("Resources/Site")]
        ),
        // One CefWebView on the `.embedded` configuration; the footprint
        // benchmark's lean case (Scripts/measure-footprint.py).
        .executableTarget(
            name: "Minimal",
            dependencies: [.product(name: "CefSwiftUI", package: "CefSwift")],
            exclude: ["cefapp.json"]
        ),
        // One page in one host with chosen CefSwift features: the
        // web-compatibility matrix (Scripts/compat-matrix.py). AppKit only:
        // it hosts browsers with CefKit's views and imports no SwiftUI.
        .executableTarget(
            name: "Compat",
            dependencies: [
                .product(name: "CefKit", package: "CefSwift"),
                .product(name: "CefPasskeys", package: "CefSwift"),
                .product(name: "CefProtectedMedia", package: "CefSwift"),
                "OwnWindowCapture",
            ],
            exclude: ["cefapp.json"]
        ),
        // End-to-end checks against the real Chromium runtime; CI runs it.
        // The app (Sources/SelfTest/SelfTest) starts Chromium and runs the
        // groups of checks; the harness (SelfTestKit) and the checks, by
        // area, are modules of their own under Sources/SelfTest, so that a
        // release build compiles them side by side and a change to one
        // area's checks recompiles that module only.
        .executableTarget(
            name: "SelfTest",
            dependencies: [
                "SelfTestKit", "SelfTestPages", "SelfTestBrowser", "SelfTestProfiles", "SelfTestGraphics",
                "SelfTestMedia", "SelfTestChromium", "SelfTestBenchmarks",
                .product(name: "CefSwiftUI", package: "CefSwift"),
            ],
            path: "Sources/SelfTest/SelfTest",
            exclude: ["cefapp.json"]
        ),
        .target(
            name: "SelfTestKit",
            dependencies: [.product(name: "CefKit", package: "CefSwift"), "OwnWindowCapture"],
            path: "Sources/SelfTest/SelfTestKit",
            // An unpacked extension the extension checks load: a test
            // fixture, not something CefSwift ships.
            resources: [.copy("Resources/TestExtension")]
        ),
        .target(
            name: "SelfTestPages",
            dependencies: selfTestDependencies + [.product(name: "CefPasskeys", package: "CefSwift")],
            path: "Sources/SelfTest/SelfTestPages"
        ),
        .target(
            name: "SelfTestBrowser",
            dependencies: selfTestDependencies + [.product(name: "CefPasskeys", package: "CefSwift")],
            path: "Sources/SelfTest/SelfTestBrowser"
        ),
        .target(
            name: "SelfTestProfiles",
            dependencies: selfTestDependencies + [.product(name: "CefPasskeys", package: "CefSwift")],
            path: "Sources/SelfTest/SelfTestProfiles"
        ),
        .target(
            name: "SelfTestGraphics",
            dependencies: selfTestDependencies + ["OwnWindowCapture"],
            path: "Sources/SelfTest/SelfTestGraphics"
        ),
        .target(
            name: "SelfTestMedia",
            dependencies: selfTestDependencies + [
                .product(name: "CefProtectedMedia", package: "CefSwift"), "SystemEngine",
            ],
            path: "Sources/SelfTest/SelfTestMedia"
        ),
        .target(
            name: "SelfTestChromium",
            dependencies: selfTestDependencies,
            path: "Sources/SelfTest/SelfTestChromium"
        ),
        .target(
            name: "SelfTestBenchmarks",
            dependencies: selfTestDependencies + ["OwnWindowCapture", "SelfTestGraphics"],
            path: "Sources/SelfTest/SelfTestBenchmarks"
        ),
        // Unit tests of the Browser example's own logic.
        .testTarget(name: "BrowserTests", dependencies: ["Browser"]),
    ]
)
