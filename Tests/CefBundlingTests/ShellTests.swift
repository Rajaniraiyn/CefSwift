import Foundation
import Testing
@testable import CefBundling

@Suite struct ShellTests {
    /// More tools at once than the machine has cores, each from a
    /// cooperative thread, as parallel tests run them. When Shell drained
    /// stderr on a global Dispatch queue, every cooperative thread blocked
    /// waiting for a drain Dispatch never started, and the whole test run
    /// hung (on a 3-core CI runner, three tests that run clang were enough).
    @Test func runsMoreToolsAtOnceThanThereAreCores() async throws {
        let count = ProcessInfo.processInfo.activeProcessorCount * 2 + 2
        let outputs = try await withThrowingTaskGroup(of: String.self) { group in
            for index in 0..<count {
                group.addTask {
                    let result = try Shell.run("/bin/sh", ["-c", "echo out\(index); echo err\(index) >&2"])
                    #expect(result.exitCode == 0)
                    #expect(result.stderr == "err\(index)\n")
                    return result.stdout
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(Set(outputs) == Set((0..<count).map { "out\($0)\n" }))
    }
}
