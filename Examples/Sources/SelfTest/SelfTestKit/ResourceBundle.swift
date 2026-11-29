import Foundation

extension Bundle {
    /// SelfTest's resources (SelfTestKit's). In the app, `Contents/Resources`, where
    /// `cef bundle` puts them; outside one (`swift run`), SwiftPM's
    /// `Bundle.module`. The `Bundle.module` of SwiftPM's native build system
    /// (Swift 6.1 and 6.2) looks in the app's root directory, where code
    /// signing allows no files, and then in the build directory, so on
    /// another Mac it stops the app (docs/bundling.md).
    package static let selfTest: Bundle = Bundle.main.resourceURL
        .flatMap { Bundle(url: $0.appendingPathComponent("CefSwiftExamples_SelfTestKit.bundle")) } ?? .module
}
