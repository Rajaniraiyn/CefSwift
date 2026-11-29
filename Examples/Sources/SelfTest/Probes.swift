import AppKit
import CefKit

/// Checks that need Chromium started with another configuration run in a
/// second instance of this app, a probe: `CEFSWIFT_SELFTEST_PROBE=<name>`
/// selects the probe, which changes the configuration
/// (``configure(_:forProbe:)``), runs its checks and quits. The instance
/// that started it prints the probe's result lines and counts its failures.
extension SelfTest {
    static let probeEnvironmentKey = "CEFSWIFT_SELFTEST_PROBE"
    static let probeRootEnvironmentKey = "CEFSWIFT_SELFTEST_PROBE_ROOT"

    /// The probe this instance runs, if it is one.
    static var probe: String? { ProcessInfo.processInfo.environment[probeEnvironmentKey] }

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

    /// Starts this app as the probe `name`, with extra `arguments` and
    /// `environment`, and reports its result lines with `label` in front.
    /// Returns the probe's output lines. The probe gets a new root cache
    /// directory, removed after it, unless given `root`, which stays.
    @discardableResult
    static func runProbe(
        _ name: String, label: String, arguments: [String] = [], root given: URL? = nil,
        environment extra: [String: String] = [:], timeout: Duration = .seconds(45)
    ) async -> [String] {
        let root = given ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("cefswift-selftest-probe-\(name)-\(UUID().uuidString)")
        defer { if given == nil { try? FileManager.default.removeItem(at: root) } }
        let child = Process()
        child.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment[probeEnvironmentKey] = name
        environment[probeRootEnvironmentKey] = root.path
        environment["SELFTEST_ONLY"] = nil
        environment["SELFTEST_ISOLATED"] = nil
        environment.merge(extra) { $1 }
        child.environment = environment
        let output = Pipe()
        child.standardOutput = output
        do {
            try child.run()
        } catch {
            check("\(label): probe starts", false, detail: "\(error)")
            return []
        }
        // Read while it runs, so a full pipe does not stall it, and report
        // each result line as it comes: a group's timings then show when
        // each check ran, not when the probe quit.
        let reader = Task.detached { () -> [String] in
            var lines: [String] = []
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    lines.append(line)
                    await MainActor.run { report(line, label) }
                }
            } catch {}
            return lines
        }
        let finished = await waitUntil(timeout: timeout) { !child.isRunning }
        if !finished { child.terminate() }
        let lines = await reader.value
        check("\(label): probe finishes", finished && child.terminationStatus == 0,
              detail: finished ? "status \(child.terminationStatus)" : "still running")
        return lines
    }

    /// Prints a probe's result line with `label` in front, and counts its
    /// failure.
    private static func report(_ line: String, _ label: String) {
        guard ["NOTE ", "PASS ", "FAIL ", "SKIP "].contains(where: line.hasPrefix) else { return }
        if line.hasPrefix("FAIL ") { failures += 1 }
        print(labelled(line, label))
    }

    /// `PASS name` as `PASS label: name`; `SKIP [category] name` as
    /// `SKIP [category] label: name`.
    private static func labelled(_ line: String, _ label: String) -> String {
        var head = String(line.prefix(5))
        var rest = line.dropFirst(5)
        if rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
            head += rest[...close] + " "
            rest = rest[rest.index(after: close)...].drop { $0 == " " }
        }
        return head + label + ": " + rest
    }
}
