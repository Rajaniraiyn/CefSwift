import Foundation

// How SelfTest runs its groups of checks and reports the results.
//
// - Each group has a deadline (`SelfTest.groupDeadlines`). A group that
//   outlives it fails with its name, and the next group runs.
// - A SKIP carries a category: `environment` when this machine could not
//   run the check (offline, no visible window, an assistive app running),
//   `limitation` when CEF cannot do what the check needs. The summary
//   counts each; `SELFTEST_STRICT=1`, which CI sets, makes environment
//   skips, and skips without a category, count as failures.
// - `SELFTEST_ISOLATED=1` runs each group in a process of its own, with its
//   own cache directory, and kills one that outlives its deadline.
// - `SELFTEST_JSON=<path>` writes every result as JSON.
// - CI splits the groups between runners itself (Scripts/select-tests.py)
//   and gives each its part as `SELFTEST_ONLY`.

/// Every line the checks print passes through here, so that results
/// printed directly, such as SKIP lines and a child process's lines, are
/// recorded too.
package func print(_ items: Any..., separator: String = " ", terminator: String = "\n") {
    let text = items.map { "\($0)" }.joined(separator: separator)
    Swift.print(text, terminator: terminator)
    for line in text.split(separator: "\n") {
        SelfTestResults.shared.record(line: String(line))
    }
}

package enum SkipCategory: String, Codable, Sendable {
    /// This machine or network could not run the check.
    case environment
    /// What the check needs is outside what CEF does.
    case limitation
    /// A SKIP line without a category.
    case uncategorized
}

package struct CheckResult: Codable, Sendable {
    package enum Status: String, Codable, Sendable { case pass, fail, skip }
    package var group: String
    package var name: String
    package var status: Status
    package var detail: String?
    var category: SkipCategory?

    /// Reads a `PASS name`, `FAIL name — detail` or
    /// `SKIP [category] name — reason` line.
    init?(line: String, group: String) {
        let status: Status
        switch line.prefix(5) {
        case "PASS ": status = .pass
        case "FAIL ": status = .fail
        case "SKIP ": status = .skip
        default: return nil
        }
        var rest = line.dropFirst(5)
        var category: SkipCategory?
        if status == .skip {
            category = .uncategorized
            if rest.hasPrefix("["), let close = rest.firstIndex(of: "]"),
               let parsed = SkipCategory(rawValue: String(rest[rest.index(after: rest.startIndex)..<close])) {
                category = parsed
                rest = rest[rest.index(after: close)...].drop { $0 == " " }
            }
        }
        // A PASS line is all name; names can contain " — " too, so the
        // detail of a FAIL or SKIP line is what follows the last one.
        let text = String(rest)
        if status != .pass, let separator = text.range(of: " — ", options: .backwards) {
            self.init(group: group, name: String(text[..<separator.lowerBound]), status: status,
                      detail: String(text[separator.upperBound...]), category: category)
        } else {
            self.init(group: group, name: text, status: status, category: category)
        }
    }

    init(group: String, name: String, status: Status, detail: String? = nil, category: SkipCategory? = nil) {
        self.group = group
        self.name = name
        self.status = status
        self.detail = detail
        self.category = category
    }
}

package struct GroupRun: Codable, Sendable {
    package enum Outcome: String, Codable, Sendable { case finished, timedOut, crashed }
    package var name: String
    package var outcome: Outcome
    package var durationSeconds: Double

    package init(name: String, outcome: Outcome, durationSeconds: Double) {
        self.name = name
        self.outcome = outcome
        self.durationSeconds = durationSeconds
    }
}

/// The results so far, from any thread.
package final class SelfTestResults: @unchecked Sendable {
    package static let shared = SelfTestResults()

    private let lock = NSLock()
    private var checks: [CheckResult] = []
    private var groups: [GroupRun] = []
    private var currentGroup = "startup"

    package var group: String {
        get { lock.withLock { currentGroup } }
        set { lock.withLock { currentGroup = newValue } }
    }

    package func record(line: String) {
        lock.withLock {
            if let result = CheckResult(line: line, group: currentGroup) { checks.append(result) }
        }
    }

    package func record(_ result: CheckResult) { lock.withLock { checks.append(result) } }
    package func record(_ run: GroupRun) { lock.withLock { groups.append(run) } }

    package var snapshot: (checks: [CheckResult], groups: [GroupRun]) { lock.withLock { (checks, groups) } }
}

package enum SelfTestReport {
    static var isStrict: Bool { ProcessInfo.processInfo.environment["SELFTEST_STRICT"] == "1" }

    /// `SELFTEST_EXPECTED_SKIPS`: the starts of check names, separated by
    /// semicolons, whose environment skips strict mode accepts, for a
    /// machine that is known not to be able to run them.
    static var expectedSkips: [String] {
        (ProcessInfo.processInfo.environment["SELFTEST_EXPECTED_SKIPS"] ?? "")
            .split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Whether macOS runs in a virtual machine, where the display has no
    /// steady refresh for frame rates to follow.
    package static let isVirtualMachine: Bool = {
        var present: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0 && present != 0
    }()

    /// Why a frame rate that is off says nothing about CefSwift here, if
    /// it does not.
    package static var unsteadyFrameRateReason: String? {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return "Low Power Mode is on" }
        if isVirtualMachine { return "macOS runs in a virtual machine" }
        return nil
    }

    /// Prints the summary and writes `SELFTEST_JSON`. Returns how many
    /// checks failed, strict skips included.
    @discardableResult
    package static func finish(failures: Int, isolated: Bool, started: ContinuousClock.Instant) -> Int {
        let (checks, groups) = SelfTestResults.shared.snapshot
        let skips = checks.filter { $0.status == .skip }
        func count(_ category: SkipCategory) -> Int { skips.filter { $0.category == category }.count }
        var failed = failures
        // Skips the environment is known to cause (`SELFTEST_EXPECTED_SKIPS`)
        // are not failures; any other skip without the limitation category is.
        let strictSkips = skips.filter { skip in
            skip.category != .limitation && !expectedSkips.contains { skip.name.hasPrefix($0) }
        }
        if isStrict, !strictSkips.isEmpty {
            failed += strictSkips.count
            Swift.print("FAIL strict: \(strictSkips.count) skip(s) without the limitation category count as " +
                        "failures with SELFTEST_STRICT=1 — " + strictSkips.map(\.name).joined(separator: "; "))
        }
        let passed = checks.filter { $0.status == .pass }.count
        Swift.print("SUMMARY \(passed) passed, \(failed) failed, \(skips.count) skipped (environment " +
                    "\(count(.environment)), limitation \(count(.limitation)), uncategorized " +
                    "\(count(.uncategorized)))" + (isolated ? ", one process per group" : "") +
                    String(format: ", %.0f s", seconds(since: started)))
        if let path = ProcessInfo.processInfo.environment["SELFTEST_JSON"], !path.isEmpty {
            struct Document: Encodable {
                var passed: Int
                var failed: Int
                var skipped: [String: Int]
                var strict: Bool
                var isolated: Bool
                var durationSeconds: Double
                var groups: [GroupRun]
                var checks: [CheckResult]
            }
            let document = Document(
                passed: passed, failed: failed,
                skipped: ["environment": count(.environment), "limitation": count(.limitation),
                          "uncategorized": count(.uncategorized)],
                strict: isStrict, isolated: isolated, durationSeconds: seconds(since: started),
                groups: groups, checks: checks)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            do {
                try encoder.encode(document).write(to: URL(fileURLWithPath: path))
            } catch {
                Swift.print("FAIL results: could not write \(path) — \(error)")
                failed += 1
            }
        }
        Swift.print(failed == 0 ? "ALL CHECKS PASSED" : "\(failed) CHECK(S) FAILED")
        return failed
    }

    package static func seconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }
}

extension SelfTest {
    /// How long each group may take; others get `defaultGroupDeadline`.
    /// Several times the longest run seen on an M3 MacBook, and room for
    /// the checks' own timeouts where they wait for the network.
    static let groupDeadlines: [String: Duration] = [
        "lifecycle": .seconds(180),
        "systemMedia": .seconds(120),
        "fairPlay": .seconds(120),
        "systemVideo": .seconds(330),
        "profileStorage": .seconds(240),
        "profilePolicy": .seconds(150),
        "systemPrompts": .seconds(150),
        "authentication": .seconds(120),
        "localization": .seconds(150),
        "internalPages": .seconds(120),
        "serviceHosts": .seconds(90),
        "serviceCalls": .seconds(120),
        "protectedMedia": .seconds(120),
        "systemEngine": .seconds(90),
        "discard": .seconds(120),
        "processes": .seconds(120),
        "security": .seconds(120),
        "nativeUI": ProcessInfo.processInfo.environment["SELFTEST_SURFACE_DUMP"] == nil ? .seconds(60) : .seconds(1200),
        "surfaces": .seconds(180),
        "session": .seconds(150),
        "extensions": ProcessInfo.processInfo.environment["SELFTEST_EXTENSIONS_DUMP"] == nil ? .seconds(420) : .seconds(500),
        "contextMenu": ProcessInfo.processInfo.environment["SELFTEST_MENU_DUMP"] == nil ? .seconds(420) : .seconds(1500),
    ]
    static let defaultGroupDeadline: Duration = .seconds(60)

    package static func deadline(of group: String) -> Duration { groupDeadlines[group] ?? defaultGroupDeadline }

    /// Reports a check that did not run, and why.
    package static func skip(_ name: String, because reason: String, _ category: SkipCategory) {
        print("SKIP [\(category.rawValue)] \(name) — \(reason)")
    }

    /// Runs one group; when it outlives its deadline, fails it and returns
    /// while its checks are still waiting.
    package static func run(group name: String, _ body: @escaping @MainActor () async -> Void) async {
        SelfTestResults.shared.group = name
        let started = ContinuousClock.now
        let limit = deadline(of: name)
        let finished = await finishes(within: limit, body)
        if !finished {
            check("\(name): the group finishes within \(limit)", false,
                  detail: "a check is still waiting; the rest of the group did not run")
        }
        SelfTestResults.shared.record(GroupRun(
            name: name, outcome: finished ? .finished : .timedOut, durationSeconds: SelfTestReport.seconds(since: started)))
        Swift.print(String(format: "GROUP %@ %.1f s", name, SelfTestReport.seconds(since: started)))
    }

    /// Whether `body` returns within `limit`. When it does not, it is
    /// cancelled and left to finish whenever it does.
    package static func finishes(within limit: Duration, _ body: @escaping @MainActor () async -> Void) async -> Bool {
        final class Once {
            var continuation: CheckedContinuation<Bool, Never>?
            func resume(_ value: Bool) {
                continuation?.resume(returning: value)
                continuation = nil
            }
        }
        let once = Once()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            let work = Task { @MainActor in
                await body()
                once.resume(true)
            }
            Task { @MainActor in
                try? await Task.sleep(for: limit)
                if once.continuation != nil {
                    work.cancel()
                    once.resume(false)
                }
            }
        }
    }
}
