import Foundation

/// Runs the system tools the plugin relies on: `curl`, `tar`, `shasum`, `cp`,
/// `codesign`, `security` and `swift`.
enum Shell {
    struct Result {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    /// Runs `tool` and captures its output.
    static func run(_ tool: String, _ arguments: [String], environment: [String: String]? = nil) throws -> Result {
        let process = makeProcess(tool, arguments, environment: environment)
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try launch(process)

        // Drain stderr on another thread so neither pipe can fill up and
        // block the tool. A thread of its own, not a Dispatch worker: when
        // every cooperative thread is blocked here (as many synchronous
        // tests at once are, on a 3-core CI runner), Dispatch starts no
        // worker for the global queue, and a drain queued there never runs.
        let stderr = Output()
        let drained = DispatchSemaphore(value: 0)
        let drain = Thread {
            stderr.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }
        drain.name = "Shell stderr"
        drain.start()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        process.waitUntilExit()

        return Result(
            exitCode: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: stderr.data, as: UTF8.self)
        )
    }

    /// Runs `tool` with its output going straight to the terminal, so
    /// progress shows as it happens. Returns the exit status.
    static func runStreaming(_ tool: String, _ arguments: [String], environment: [String: String]? = nil) throws -> Int32 {
        let process = makeProcess(tool, arguments, environment: environment)
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError
        try launch(process)
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Runs `tool` and throws, including its error output and `hint`, if it
    /// fails.
    @discardableResult
    static func runChecked(_ tool: String, _ arguments: [String], hint: String,
                           environment: [String: String]? = nil) throws -> Result {
        let result = try run(tool, arguments, environment: environment)
        guard result.exitCode == 0 else {
            var message = "'\(([tool] + arguments).joined(separator: " "))' failed with exit code \(result.exitCode)."
            let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !stderr.isEmpty { message += "\n  \(stderr)" }
            message += "\n  \(hint)"
            throw BundlingError(message)
        }
        return result
    }

    private static func makeProcess(_ tool: String, _ arguments: [String], environment: [String: String]?) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        if let environment { process.environment = environment }
        return process
    }

    private static func launch(_ process: Process) throws {
        do {
            try process.run()
        } catch {
            throw BundlingError(
                "Could not run \(process.executableURL?.path ?? "a tool"): \(error.localizedDescription)"
            )
        }
    }

    /// Output read on a background thread; read only after it finishes.
    private final class Output: @unchecked Sendable {
        var data = Data()
    }
}
