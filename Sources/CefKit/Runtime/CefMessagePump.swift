import AppKit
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
///
/// With ``CefRuntime/MessageLoop/chromium`` none of that applies. Chromium
/// keeps its own run loop source and timer on the main run loop, in the
/// common modes, and wakes the main thread exactly when work is posted or
/// comes due; the pump only puts `cef_run_message_loop()` on the stack.
/// When Chromium starts before the app's run loop, as it does with
/// `CefSwiftApp`, `-[CefApplication run]` runs Chromium's loop, and
/// Chromium runs `-[NSApplication run]` inside it: the same stack as
/// Chrome's, so `stop:` ends the app's loop as it would without Chromium.
/// Started later, from inside the app's loop, the pump starts Chromium's
/// loop from a run loop timer instead.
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

    /// Which loop runs Chromium's work; set before ``start()``.
    var messageLoop: CefRuntime.MessageLoop = .external

    private var timer: Timer?
    private var isRunning = false
    /// Whether `cef_run_message_loop()` is on the stack
    /// (``CefRuntime/MessageLoop/chromium``).
    private(set) var isRunningChromiumLoop = false
    /// Called once `cef_run_message_loop()` has returned.
    private var chromiumLoopDidEnd: (() -> Void)?
    /// Whether Chromium's loop runs below `-[NSApplication run]`
    /// (``runApplication()``) rather than inside it.
    private(set) var runsUnderApplication = false
    /// Whether the app asked its outermost run loop to stop (`stop:`).
    var applicationAskedToStop = false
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
        if messageLoop == .chromium {
            // Before the app's run loop: `-[CefApplication run]` calls
            // runApplication(). Otherwise from inside it.
            runsUnderApplication = !NSApp.isRunning
            if !runsUnderApplication { startChromiumLoop() }
        } else {
            schedule(after: Self.busyInterval)
        }
    }

    /// Runs Chromium's own loop inside the app's: `cef_run_message_loop()`
    /// finds `NSApp` running, and takes events itself until it is told to
    /// quit. Started from a run loop timer rather than a block on the main
    /// queue, which would hold that queue (and the main actor) for as long
    /// as the loop runs. Only in the default mode, so it never starts
    /// inside a menu's or a drag's tracking loop.
    private func startChromiumLoop() {
        let timer = Timer(fire: Date(), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                self.timer = nil
                self.isRunningChromiumLoop = true
                cef_run_message_loop()
                self.isRunningChromiumLoop = false
                guard let didEnd = self.chromiumLoopDidEnd else {
                    // Chromium ended its loop by itself: nothing would run
                    // its work any more, so it starts again.
                    CefLog.error("CefSwift: Chromium's message loop returned unasked; starting it again")
                    if self.isRunning { self.startChromiumLoop() }
                    return
                }
                self.chromiumLoopDidEnd = nil
                // Out of this timer's callout first.
                DispatchQueue.main.async { didEnd() }
            }
        }
        RunLoop.main.add(timer, forMode: .default)
        self.timer = timer
    }

    /// How ``runApplication()`` ended.
    enum ApplicationLoopEnd {
        /// The app's `stop:` ended `-[NSApplication run]`.
        case stopped
        /// Chromium's loop was quit to terminate; the app's loop runs
        /// again to finish.
        case quit
    }

    /// Whether ``quitChromiumLoop(then:)`` is waiting for the loop to return.
    var isQuittingChromiumLoop: Bool { chromiumLoopDidEnd != nil }

    /// Whether `-[CefApplication run]` should run Chromium's loop.
    var wantsToRunApplication: Bool {
        isRunning && messageLoop == .chromium && runsUnderApplication && !isRunningChromiumLoop
    }

    /// Runs Chromium's loop, which finds `NSApp` not running and runs
    /// `-[NSApplication run]` inside itself, as in Chrome
    /// (`MessagePumpNSApplication::DoRun`). Called by
    /// `-[CefApplication run]`. Returns when that ends: through the app's
    /// `stop:`, or through ``quitChromiumLoop(then:)``, whose `didEnd` is
    /// then queued for the app's loop.
    func runApplication() -> ApplicationLoopEnd {
        applicationAskedToStop = false
        while true {
            isRunningChromiumLoop = true
            cef_run_message_loop()
            isRunningChromiumLoop = false
            if let didEnd = chromiumLoopDidEnd {
                chromiumLoopDidEnd = nil
                DispatchQueue.main.async { didEnd() }
                return .quit
            }
            if applicationAskedToStop || !isRunning {
                applicationAskedToStop = false
                return .stopped
            }
            // Chromium ended its loop by itself: nothing would run its
            // work any more, so it starts again.
            CefLog.error("CefSwift: Chromium's message loop returned unasked; starting it again")
        }
    }

    /// Asks Chromium's own loop to return, which it does once every
    /// Chromium window has closed; `didEnd` runs after it has.
    func quitChromiumLoop(then didEnd: @escaping () -> Void) {
        guard isRunningChromiumLoop else {
            didEnd()
            return
        }
        guard chromiumLoopDidEnd == nil else { return }
        chromiumLoopDidEnd = didEnd
        Self.withoutChromiumsTerminationNotice { cef_quit_message_loop() }
    }

    /// Runs `body` with `NSApplication.willTerminateNotification` posts
    /// for the application dropped.
    ///
    /// Quitting Chromium's loop releases its last keep-alive, and Chromium
    /// then posts that notification itself
    /// (`chrome::HandleAppExitingForPlatform`), as Chrome ends
    /// `-[NSApplication run]` that way. Here the app has not terminated
    /// yet: it does once Chromium has shut down, and AppKit posts the
    /// notification then. Without this, observers would hear it twice,
    /// the first time while Chromium is still running.
    private nonisolated static func withoutChromiumsTerminationNotice(_ body: () -> Void) {
        let selector = NSSelectorFromString("postNotificationName:object:userInfo:")
        guard let method = class_getInstanceMethod(NotificationCenter.self, selector) else {
            body()
            return
        }
        typealias Post = @convention(c) (AnyObject, Selector, NSString, AnyObject?, NSDictionary?) -> Void
        let original = method_getImplementation(method)
        let post = unsafeBitCast(original, to: Post.self)
        let name = NSApplication.willTerminateNotification.rawValue
        // Sendable, so no main-actor check: other threads post meanwhile.
        let filter: @convention(block) @Sendable (AnyObject, NSString, AnyObject?, NSDictionary?) -> Void = {
            center, notification, object, userInfo in
            // Only this name, and only for the application object.
            if notification as String == name, object is NSApplication { return }
            post(center, selector, notification, object, userInfo)
        }
        let replacement = imp_implementationWithBlock(filter)
        method_setImplementation(method, replacement)
        body()
        method_setImplementation(method, original)
        imp_removeBlock(replacement)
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
        guard isRunning, messageLoop == .external else { return }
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
