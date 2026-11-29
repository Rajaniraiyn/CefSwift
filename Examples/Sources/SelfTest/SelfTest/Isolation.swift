import Foundation
import SelfTestBenchmarks
import SelfTestKit

// How SelfTest picks its groups (`SELFTEST_ONLY`) and runs each in a
// process of its own (`SELFTEST_ISOLATED`); Harness.swift in SelfTestKit
// has the rest of the harness.

extension SelfTest {
    /// The groups `SELFTEST_ONLY` names, or all of them.
    static var selectedGroups: [(name: String, run: @MainActor () async -> Void)] {
        let only = ProcessInfo.processInfo.environment["SELFTEST_ONLY"]
            .map { Set($0.split(separator: ",").map(String.init)) }
        return checkGroups.filter { only?.contains($0.name) ?? true }
    }

    // MARK: One process per group

    static var isIsolatedParent: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["SELFTEST_ISOLATED"] == "1"
            && environment[relaunchEnvironmentKey] == nil && environment[probeEnvironmentKey] == nil
            && Benchmarks.requested == nil && !ServiceBenchmark.isRequested
    }

    /// Runs each selected group in a child process and returns the exit
    /// status: the number of failed checks.
    static func runIsolated() -> Int32 {
        let started = ContinuousClock.now
        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        var failures = 0
        for group in selectedGroups {
            SelfTestResults.shared.group = group.name
            let groupStarted = ContinuousClock.now
            var environment = ProcessInfo.processInfo.environment
            environment["SELFTEST_ISOLATED"] = nil
            environment["SELFTEST_JSON"] = nil
            environment["SELFTEST_STRICT"] = nil
            environment["SELFTEST_ONLY"] = group.name
            environment["SELFTEST_ISOLATED_CHILD"] = "1"
            let child = Process()
            child.executableURL = executable
            child.environment = environment
            let output = Pipe()
            child.standardOutput = output
            let reader = ChildOutput(output.fileHandleForReading)
            let exited = DispatchSemaphore(value: 0)
            child.terminationHandler = { _ in exited.signal() }
            do {
                try child.run()
            } catch {
                Swift.print("FAIL \(group.name): the process starts — \(error)")
                SelfTestResults.shared.record(line: "FAIL \(group.name): the process starts — \(error)")
                failures += 1
                continue
            }
            reader.start()
            // Startup and quit on top of the group's own deadline.
            let limit = deadline(of: group.name) + .seconds(45)
            var outcome = GroupRun.Outcome.finished
            if exited.wait(timeout: .now() + .seconds(Int(limit.components.seconds))) == .timedOut {
                outcome = .timedOut
                child.terminate()
                if exited.wait(timeout: .now() + 5) == .timedOut {
                    kill(child.processIdentifier, SIGKILL)
                    exited.wait()
                }
            }
            reader.finish()
            // The child has exited, its helpers with it: its cache goes.
            SelfTestCleanup.remove(ownedBy: child.processIdentifier)
            failures += reader.failures
            let status = child.terminationStatus
            if outcome == .timedOut {
                let line = "FAIL \(group.name): the group finishes within \(limit) — the process was killed"
                Swift.print(line)
                SelfTestResults.shared.record(line: line)
                failures += 1
            } else if child.terminationReason == .uncaughtSignal || (status != 0 && reader.failures == 0) {
                outcome = .crashed
                let line = "FAIL \(group.name): the process exits normally — " +
                    (child.terminationReason == .uncaughtSignal ? "signal \(status)" : "status \(status)")
                Swift.print(line)
                SelfTestResults.shared.record(line: line)
                failures += 1
            }
            SelfTestResults.shared.record(GroupRun(
                name: group.name, outcome: outcome, durationSeconds: SelfTestReport.seconds(since: groupStarted)))
            Swift.print(String(format: "GROUP %@ %.1f s (own process)", group.name,
                               SelfTestReport.seconds(since: groupStarted)))
        }
        // 124 is the watchdog's.
        return Int32(min(SelfTestReport.finish(failures: failures, isolated: true, started: started), 123))
    }

    /// Forwards a child's result lines as they arrive and records them;
    /// leaves out its own summary, which the parent prints for all groups.
    final class ChildOutput: @unchecked Sendable {
        private let handle: FileHandle
        private let done = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var failed = 0

        init(_ handle: FileHandle) { self.handle = handle }

        var failures: Int { lock.withLock { failed } }

        func start() {
            Thread.detachNewThread { [self] in
                var buffer = Data()
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    while let newline = buffer.firstIndex(of: 0x0A) {
                        let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                        buffer.removeSubrange(buffer.startIndex...newline)
                        forward(line)
                    }
                }
                if !buffer.isEmpty { forward(String(decoding: buffer, as: UTF8.self)) }
                done.signal()
            }
        }

        private func forward(_ line: String) {
            if line == "ALL CHECKS PASSED" || line.hasSuffix("CHECK(S) FAILED") || line.hasPrefix("SUMMARY ") {
                return
            }
            if line.hasPrefix("FAIL ") { lock.withLock { failed += 1 } }
            Swift.print(line)
            SelfTestResults.shared.record(line: line)
        }

        /// Waits for the rest of the output. Helper processes can hold the
        /// pipe open for a moment after the child exits.
        func finish() {
            if done.wait(timeout: .now() + 10) == .timedOut { try? handle.close() }
        }
    }
}
