import AppKit
@_spi(Testing) import CefKit
import Foundation
import SelfTestKit

extension Benchmarks {
    /// `-benchmark chromiumTimers`: how late a timer of Chromium's own
    /// main thread runs, under the message loop the app was started with
    /// (`-messageLoop external` or `chromium`). Each timer is posted from
    /// inside a Chromium main-thread task, as Chromium's code sets them,
    /// after the main thread has been quiet for 400 ms, with one windowed
    /// page open and still. Prints one line per delay: median, 95th
    /// percentile and largest lateness in milliseconds.
    static func chromiumTimers() async {
        let loop = CefRuntime.shared.configuration?.messageLoop == .external ? "external" : "chromium"
        guard let hosted = await HostedBenchmarkPage(.windowed, url: URL(string: "selftest://bench/page.html")!) else {
            print("bench error: no page")
            return
        }
        _ = try? await hosted.page.waitUntilLoaded(timeout: .seconds(20))
        try? await Task.sleep(for: .seconds(2))
        for delay in [1, 4, 16, 50, 100, 250] {
            var late: [Double] = []
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(400))
                let posted = ContinuousClock.now
                let ran: Duration = await withCheckedContinuation { continuation in
                    CefRuntime.shared.postChromiumTimer(after: .milliseconds(delay)) {
                        continuation.resume(returning: ContinuousClock.now - posted)
                    }
                }
                late.append(max(0, (ran - .milliseconds(delay)).benchMilliseconds))
            }
            late.sort()
            print(String(format: "bench chromiumTimers %@ delay %d ms: late median %.2f p95 %.2f max %.2f ms",
                         loop, delay, late[late.count / 2], late[Int(Double(late.count) * 0.95)], late[late.count - 1]))
            // The same delay on a run loop timer of the app's own, in the
            // common modes and without tolerance: what the run loop gives.
            var own: [Double] = []
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(400))
                let posted = ContinuousClock.now
                let ran: Duration = await withCheckedContinuation { continuation in
                    let timer = CFRunLoopTimerCreateWithHandler(
                        nil, CFAbsoluteTimeGetCurrent() + Double(delay) / 1000, 0, 0, 0
                    ) { _ in continuation.resume(returning: ContinuousClock.now - posted) }
                    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, .commonModes)
                }
                own.append(max(0, (ran - .milliseconds(delay)).benchMilliseconds))
            }
            own.sort()
            print(String(format: "bench chromiumTimers run loop timer delay %d ms: late median %.2f p95 %.2f max %.2f ms",
                         delay, own[own.count / 2], own[Int(Double(own.count) * 0.95)], own[own.count - 1]))
        }
        await hosted.close()
    }
}
