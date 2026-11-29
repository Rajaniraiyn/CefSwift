import Darwin
import Foundation

/// The helper processes of this app, as the checks and benchmarks measure them.
extension SelfTest {
    /// The physical footprint of `pid` in megabytes; `nil` once it has exited.
    package static func footprint(of pid: Int32) -> Int? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard result == 0, kill(pid, 0) == 0 else { return nil }
        return Int(info.ri_phys_footprint / 1_048_576)
    }

    /// This app's renderer processes.
    package static func rendererProcesses() -> [Int32] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-x", "-o", "pid=,ppid=,command="]
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return [] }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: output, as: UTF8.self).split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = Int32(fields[0]), Int32(fields[1]) == getpid(),
                  fields[2].contains("--type=renderer") else { return nil }
            return pid
        }
    }
}
