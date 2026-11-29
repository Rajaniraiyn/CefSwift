// swift-tools-version: 6.0
import PackageDescription

// One window and Check for Updates…, with Sparkle 2. A package of its own,
// so that CefSwift and the other examples do not depend on Sparkle.
let package = Package(
    name: "CefSwiftSparkleExample",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(name: "CefSwift", path: "../.."),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        .executableTarget(
            name: "SparkleExample",
            dependencies: [
                .product(name: "CefSwiftUI", package: "CefSwift"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            exclude: ["cefapp.json"]
        ),
    ]
)
