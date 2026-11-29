import AppKit
import CefKit
import SelfTestChromium
import SelfTestGraphics
import SelfTestKit
import SelfTestMedia
import SelfTestProfiles

/// The probes this app can run as (Probes.swift in SelfTestKit starts them).
extension SelfTest {
    /// The checks of each probe.
    static let probes: [String: @MainActor () async -> Void] = [
        "chromiumSignIn": chromiumSignInProbeChecks,
        "localization": localizationProbeChecks,
        "policies": policiesProbeChecks,
        "surfaceInventory": surfaceInventoryProbe,
        "widevine": widevineProbeChecks,
        "systemMedia": systemMediaProbeChecks,
        "fairPlay": fairPlayProbeChecks,
        "systemVideo": systemVideoProbeChecks,
        "profilePersistence": profilePersistenceProbeChecks,
        "launchPrompts": launchPromptsProbeChecks,
        "quitWhilePending": quitWhilePendingProbeChecks,
        "tabHosting": tabHostingProbe,
        "chromeTabStrip": chromeTabStripProbe,
        "extensionSurvey": extensionSurveyProbe,
        "extensions": extensionProbeChecks,
        "tabResearch": tabResearchProbe,
        "sessionRestore": sessionRestoreProbe,
        "messageLoop": messageLoopProbeChecks,
        "stopRun": stopRunProbeChecks,
    ]

    /// Changes the configuration for the probe `name`.
    static func configure(_ configuration: inout CefRuntime.Configuration, forProbe name: String) {
        switch name {
        case "chromiumSignIn":
            configuration.authenticationPrompt = .chromium
        case "localization":
            configureLocalizationProbe(&configuration)
        case "policies":
            configurePoliciesProbe(&configuration)
        case "surfaceInventory":
            configureSurfaceInventoryProbe(&configuration)
        case "widevine":
            configuration.services.protectedMedia = .automatic
        case "systemMedia":
            configuration.services.systemMediaDecoders = .audio
            // The checks play audio without a click.
            configuration.extraCommandLineSwitches["autoplay-policy"] = "no-user-gesture-required"
        case "messageLoop":
            configuration.messageLoop = .external
        case "systemVideo":
            configuration.services.systemMediaDecoders = [.audio, .video]
            configuration.extraCommandLineSwitches["autoplay-policy"] = "no-user-gesture-required"
        case "launchPrompts":
            configureLaunchPromptsProbe(&configuration)
        case "extensionSurvey", "extensions":
            configureExtensionProbe(&configuration)
        case "tabResearch":
            if ProcessInfo.processInfo.environment["CEFSWIFT_RESEARCH"]?.hasPrefix("listener=") == true {
                configureExtensionProbe(&configuration)
            }
            // CEFSWIFT_RESEARCH_SWITCHES="name=value name2" for an experiment.
            for item in (ProcessInfo.processInfo.environment["CEFSWIFT_RESEARCH_SWITCHES"] ?? "").split(separator: " ") {
                let parts = item.split(separator: "=", maxSplits: 1)
                if parts[0] == "disable-features", parts.count > 1 {
                    for feature in parts[1].split(separator: ",") { configuration.disabledFeatures.insert(String(feature)) }
                    continue
                }
                configuration.extraCommandLineSwitches[String(parts[0])] = parts.count > 1 ? String(parts[1]) : ""
            }
        default:
            break
        }
    }
}
