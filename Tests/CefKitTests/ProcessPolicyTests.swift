import Testing

@testable import CefKit

@Suite struct ProcessPolicyTests {
    static let reducer = "V8Flag_memory_reducer_limit_based"

    /// V8's limit-based memory reducer is on in every preset, and an app
    /// that disables it wins.
    @Test func limitBasedMemoryReducerInEveryPreset() {
        for configuration in [CefRuntime.Configuration(), .embedded, .chrome] {
            #expect(configuration.chromiumFeatures.enabled.contains(Self.reducer))
        }
        var configuration = CefRuntime.Configuration()
        configuration.disabledFeatures = [Self.reducer]
        #expect(!configuration.chromiumFeatures.enabled.contains(Self.reducer))
        #expect(configuration.chromiumFeatures.disabled.contains(Self.reducer))
    }

    @Test func presetsChooseTheirPolicy() {
        #expect(CefRuntime.Configuration().processPolicy == .automatic)
        #expect(CefRuntime.Configuration.chrome.processPolicy == .automatic)
        #expect(CefRuntime.Configuration.embedded.processPolicy == .onDemand)
    }

    @Test func standardAddsNothing() {
        var configuration = CefRuntime.Configuration()
        configuration.services.systemNotifications = .automatic
        configuration.savedFrames = .automatic
        configuration.enabledFeatures = ["A"]
        configuration.disabledFeatures = ["B"]
        #expect(configuration.chromiumFeatures.enabled.subtracting([Self.reducer]) == ["A"])
        #expect(configuration.chromiumFeatures.disabled == ["B"])
    }

    @Test func policiesAddTheirFeatures() {
        var configuration = CefRuntime.Configuration()
        configuration.services.systemNotifications = .automatic
        configuration.savedFrames = .automatic
        configuration.processPolicy = .onDemand
        #expect(configuration.chromiumFeatures.enabled.subtracting([Self.reducer]).isEmpty)
        #expect(configuration.chromiumFeatures.disabled == ["SpareRendererForSitePerProcess"])
        configuration.processPolicy = .minimal
        #expect(configuration.chromiumFeatures.enabled.subtracting([Self.reducer]) == ["NetworkServiceInProcess2"])
        #expect(configuration.chromiumFeatures.disabled == ["SpareRendererForSitePerProcess"])
    }

    /// Chromium asks macOS for notification authorization at launch when
    /// it uses system notifications, so no preset does.
    @Test func systemNotificationsAreOffInEveryPreset() {
        for configuration in [CefRuntime.Configuration(), .embedded, .chrome] {
            #expect(configuration.services.systemNotifications == .disabled)
            #expect(configuration.chromiumFeatures.disabled.contains("SystemNotifications"))
            #expect(!configuration.chromiumFeatures.enabled.contains("SystemNotifications"))
        }
        var optedIn = CefRuntime.Configuration.chrome
        optedIn.services.systemNotifications = .automatic
        #expect(!optedIn.chromiumFeatures.disabled.contains("SystemNotifications"))
        // An app that enables the feature itself wins, as with any feature.
        var enabled = CefRuntime.Configuration()
        enabled.enabledFeatures = ["SystemNotifications"]
        #expect(!enabled.chromiumFeatures.disabled.contains("SystemNotifications"))
        #expect(enabled.chromiumFeatures.enabled.contains("SystemNotifications"))
    }

    @Test func appFeaturesWinOverThePolicy() {
        var configuration = CefRuntime.Configuration()
        configuration.processPolicy = .minimal
        configuration.enabledFeatures = ["SpareRendererForSitePerProcess"]
        configuration.disabledFeatures = ["NetworkServiceInProcess2"]
        configuration.savedFrames = .automatic
        #expect(configuration.chromiumFeatures.enabled.subtracting([Self.reducer]) == ["SpareRendererForSitePerProcess"])
        #expect(configuration.chromiumFeatures.disabled == ["NetworkServiceInProcess2", "SystemNotifications"])
    }

    /// Every preset keeps at most 5 frames of hidden pages, as Chrome ends
    /// up doing; `.automatic` leaves Chromium's scaling limit of 10 on.
    @Test func savedFramesAreLimitedInEveryPreset() {
        for configuration in [CefRuntime.Configuration(), .embedded, .chrome] {
            #expect(configuration.savedFrames == .limited)
            #expect(configuration.chromiumFeatures.disabled.contains("ScalableFrameEviction"))
        }
        var automatic = CefRuntime.Configuration()
        automatic.savedFrames = .automatic
        #expect(!automatic.chromiumFeatures.disabled.contains("ScalableFrameEviction"))
        var enabled = CefRuntime.Configuration()
        enabled.enabledFeatures = ["ScalableFrameEviction"]
        #expect(!enabled.chromiumFeatures.disabled.contains("ScalableFrameEviction"))
    }
}
