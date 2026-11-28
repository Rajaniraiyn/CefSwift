import CCef
import Foundation

/// Runs Chromium's message loop from the main run loop.
///
/// Chromium asks for work through `on_schedule_message_pump_work`. A single
/// one-shot timer serves those requests: it fires at the earliest requested
/// time, and is re-armed after every slice of work. This follows cefclient's
/// `MainMessageLoopExternalPump`, with one difference: how often the timer
/// fires when nothing asks for work.
///
/// CEF reports work posted from other threads, but not the delayed work
/// that Chromium's main thread posts for itself while it runs (its timers),
/// so the timer has to look again on its own. cefclient looks 30 times a
/// second, always. CefKit does the same for a quarter of a second after
/// each request (work often sets a short timer); once that has gone by
/// without another, it looks only every
/// ``CefRuntime/EnergyPolicy/idleMessageLoopInterval`` (a quarter of a
/// second by default), until the next request. An idle browser then wakes
/// its main thread about 4 times a second instead of 30. A timer of Chromium's
/// own main thread that comes due meanwhile runs up to that much late;
/// input, pages, the network and other processes all arrive as requests
/// and run at once.
///
/// A slice of work is no sign of a busy Chromium: CEF runs its loop for up
/// to 10 ms, until no task is due within that time, so slices that run a
/// timer are long whatever the timer does.
@MainActor
final class CefMessagePump {
    /// How often the timer looks after a request.
    static let busyInterval: TimeInterval = 1.0 / 30
    /// How long Chromium has to stay quiet before the timer slows down.
    static let quietPeriod: TimeInterval = 0.25
    /// How long after the pump starts the timer keeps looking 30 times a
    /// second regardless: Chromium's start-up sets many timers of its own.
    static let startupPeriod: TimeInterval = 10

    /// How often the timer looks once Chromium has been quiet for
    /// ``quietPeriod``; `nil` keeps ``busyInterval``.
    var idleInterval: TimeInterval?

    private var timer: Timer?
    private var isRunning = false
    /// Whether Chromium is running work right now: code called from here is
    /// inside a CEF callback.
    private(set) var isPerformingWork = false
    private var wasReentered = false
    /// When Chromium last asked for work.
    private(set) var lastBusy = Date()
    /// When the pump started.
    private(set) var startedAt = Date()

    func start() {
        guard !isRunning else { return }
        isRunning = true
        startedAt = Date()
        lastBusy = startedAt
        schedule(after: Self.busyInterval)
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
    }

    /// Handles `on_schedule_message_pump_work`, which CEF calls from any thread.
    nonisolated func scheduleWork(delayMilliseconds: Int64) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.workRequested(delayMilliseconds: delayMilliseconds)
            }
        }
    }

    /// How long until the timer looks again when nothing asks for work.
    func heartbeatInterval(now: Date = Date()) -> TimeInterval {
        guard let idleInterval, now.timeIntervalSince(startedAt) >= Self.startupPeriod,
              now.timeIntervalSince(lastBusy) >= Self.quietPeriod
        else { return Self.busyInterval }
        return max(idleInterval, Self.busyInterval)
    }

    private func workRequested(delayMilliseconds: Int64) {
        guard isRunning else { return }
        lastBusy = Date()
        if delayMilliseconds <= 0 {
            timer?.invalidate()
            timer = nil
            performWork()
        } else {
            schedule(after: min(TimeInterval(delayMilliseconds) / 1000, Self.busyInterval))
        }
    }

    /// Arms the timer to fire after `delay`, unless it is already due sooner.
    private func schedule(after delay: TimeInterval) {
        let fireDate = Date(timeIntervalSinceNow: delay)
        if let timer {
            guard fireDate < timer.fireDate else { return }
            timer.invalidate()
        }
        let timer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.timer = nil
                self?.performWork()
            }
        }
        // Common modes keep the pump running during window drags and menu
        // tracking. A little tolerance lets macOS fire it with other timers.
        timer.tolerance = delay > Self.busyInterval ? delay / 10 : 0
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func performWork() {
        guard isRunning else { return }
        // Work can trigger a nested run loop that fires the timer again.
        // Chromium does not support re-entering its loop, so note the
        // request and run it once the outer call returns.
        guard !isPerformingWork else {
            wasReentered = true
            return
        }
        isPerformingWork = true
        wasReentered = false
        cef_do_message_loop_work()
        isPerformingWork = false

        guard isRunning else { return }
        if wasReentered {
            schedule(after: 0)
        } else if timer == nil {
            schedule(after: heartbeatInterval())
        }
    }
}
