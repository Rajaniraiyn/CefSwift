import Foundation
import Testing
@testable import CefBundling

/// The code inside a package's framework that `cef bundle` signs before the
/// framework: Sparkle's layout, with its `Versions/Current` links.
struct NestedCodeTests {
    /// Sparkle 2's framework as SwiftPM builds it, with empty files: the
    /// test reads them as Mach-O files by name.
    func sparkleFramework() throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("cefswift-nested-\(UUID().uuidString)")
        let framework = root.appendingPathComponent("Sparkle.framework")
        let version = framework.appendingPathComponent("Versions/B")
        for file in [
            "Sparkle", "Autoupdate", "Resources/Info.plist",
            "Updater.app/Contents/MacOS/Updater", "Updater.app/Contents/Info.plist",
            "XPCServices/Installer.xpc/Contents/MacOS/Installer",
            "XPCServices/Downloader.xpc/Contents/MacOS/Downloader",
        ] {
            let url = version.appendingPathComponent(file)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        try fm.createSymbolicLink(atPath: framework.appendingPathComponent("Versions/Current").path, withDestinationPath: "B")
        for link in ["Sparkle", "Autoupdate", "Updater.app", "XPCServices", "Resources"] {
            try fm.createSymbolicLink(atPath: framework.appendingPathComponent(link).path,
                                      withDestinationPath: "Versions/Current/\(link)")
        }
        return framework
    }

    /// Executables have no install name; the framework's binary has one.
    func readMachO(_ url: URL) -> MachOFile? {
        switch url.lastPathComponent {
        case "Sparkle":
            MachOFile(slices: [.init(architecture: "arm64", installName: "@rpath/Sparkle.framework/Versions/B/Sparkle")])
        case "Autoupdate", "Updater", "Installer", "Downloader":
            MachOFile(slices: [.init(architecture: "arm64")])
        default:
            nil
        }
    }

    @Test func findsSparklesHelpersOnceAndInsideOut() throws {
        let framework = try sparkleFramework()
        defer { try? FileManager.default.removeItem(at: framework.deletingLastPathComponent()) }
        let items = try NestedCode.items(in: framework, readMachO: readMachO)
        let base = framework.resolvingSymlinksInPath().path
        let names = items.map { String($0.url.resolvingSymlinksInPath().path.dropFirst(base.count + 1)) }
        #expect(Set(names) == [
            "Versions/B/Autoupdate", "Versions/B/Updater.app",
            "Versions/B/XPCServices/Installer.xpc", "Versions/B/XPCServices/Downloader.xpc",
        ])
        #expect(items.allSatisfy { !$0.isLibrary })
        // Each before anything that contains it: deeper paths first.
        let depths = items.map(\.url.pathComponents.count)
        #expect(depths == depths.sorted(by: >))
    }

    /// SwiftPM unpacks a binary target's XCFramework under `.build/artifacts`
    /// and links it from there; Swift Build copies nothing into the products.
    @Test func binaryTargetFrameworksAreFoundInTheArtifacts() throws {
        let fm = FileManager.default
        let build = fm.temporaryDirectory.appendingPathComponent("cefswift-artifacts-\(UUID().uuidString)/.build")
        let xcframework = build.appendingPathComponent("artifacts/sparkle/Sparkle/Sparkle.xcframework")
        for slice in ["macos-arm64_x86_64/Sparkle.framework", "ios-arm64/Sparkle.framework"] {
            try fm.createDirectory(at: xcframework.appendingPathComponent(slice), withIntermediateDirectories: true)
        }
        let products = build.appendingPathComponent("out/Products/Release")
        try fm.createDirectory(at: products, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: build.deletingLastPathComponent()) }
        let slices = BuiltProduct.binaryTargetSlices(nearProducts: products)
        #expect(slices.map(\.lastPathComponent) == ["macos-arm64_x86_64"])
        #expect(BuiltProduct.binaryTargetSlices(nearProducts: URL(fileURLWithPath: "/nonexistent/Products")).isEmpty)
    }

    @Test func aFrameworkWithoutNestedCodeHasNone() throws {
        let fm = FileManager.default
        let framework = fm.temporaryDirectory.appendingPathComponent("cefswift-nested-\(UUID().uuidString)/Plain.framework")
        let binary = framework.appendingPathComponent("Versions/A/Plain")
        try fm.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: binary)
        defer { try? fm.removeItem(at: framework.deletingLastPathComponent()) }
        #expect(try NestedCode.items(in: framework) { _ in MachOFile(slices: [.init(architecture: "arm64")]) }.isEmpty)
    }

    /// Autoupdate's application identifier would need a provisioning
    /// profile once signed with a team; what the code may do is kept.
    @Test func identityEntitlementsAreDropped() {
        let kept = NestedCode.keptEntitlements([
            "com.apple.application-identifier": .string("org.sparkle-project.Sparkle.Autoupdate"),
            "com.apple.developer.team-identifier": .string("A1B2C3D4E5"),
            "com.apple.security.network.client": .bool(true),
        ])
        #expect(kept == ["com.apple.security.network.client": .bool(true)])
    }

    @Test func nestedFrameworksAreSignedAsLibraries() throws {
        let fm = FileManager.default
        let framework = fm.temporaryDirectory.appendingPathComponent("cefswift-nested-\(UUID().uuidString)/Outer.framework")
        let inner = framework.appendingPathComponent("Versions/A/Frameworks/Inner.framework")
        try fm.createDirectory(at: inner.appendingPathComponent("Versions/A"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: framework.deletingLastPathComponent()) }
        let items = try NestedCode.items(in: framework) { _ in nil }
        #expect(items.map { $0.url.resolvingSymlinksInPath().path } == [inner.resolvingSymlinksInPath().path])
        #expect(items.map(\.isLibrary) == [true])
    }
}
