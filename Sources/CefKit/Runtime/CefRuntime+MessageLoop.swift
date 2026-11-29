import CCef
import CefBase

extension CefRuntime {
    /// Which loop runs Chromium's main-thread work inside the app's run
    /// loop. Set it in ``CefRuntime/Configuration/messageLoop``.
    ///
    /// Both run Chromium on the main thread, beside SwiftUI and AppKit, and
    /// keep it running during menus, window drags and modal sessions.
    public enum MessageLoop: Sendable, Equatable {
        /// Chromium's own message loop (`cef_run_message_loop`), as Chrome
        /// runs it. The default.
        ///
        /// Chromium wakes the main thread through a run loop source and a
        /// timer of its own, in the common modes, at the moment work is
        /// posted or comes due: nothing polls, and nothing wakes while
        /// Chromium has no work.
        ///
        /// When the runtime starts before the app's run loop, as
        /// `CefSwiftApp` and an app calling ``CefRuntime/initialize(configuration:)``
        /// from `main` do, `-[CefApplication run]` runs Chromium's loop and
        /// Chromium runs `-[NSApplication run]` inside it: Chrome's own
        /// arrangement. `stop:` ends the app's `run()` as it would without
        /// Chromium, and Chromium's work waits until `run()` is called
        /// again. Started later, from inside a running app, CefKit starts
        /// Chromium's loop inside the app's from a run loop timer; there
        /// `stop:` of the app's outermost loop has no effect (CefKit logs
        /// it), so such an app that relies on `stop:` should use
        /// ``external``.
        ///
        /// Quitting goes through `terminate:`: CefKit closes the pages,
        /// ends Chromium's loop, shuts Chromium down, then lets the app
        /// terminate.
        case chromium

        /// CEF's external message pump (`cef_do_message_loop_work`), run
        /// from a run loop timer at the times Chromium asks for.
        ///
        /// CEF reports work other threads post, but not the timers
        /// Chromium's main thread sets for itself, so the pump also looks
        /// on its own (see ``CefRuntime/EnergyPolicy/idleMessageLoopInterval``):
        /// such a timer can run that much late. Each call runs Chromium's
        /// due tasks and does not return while another is due within
        /// 10 ms: it polls the queue until then. A page that keeps a
        /// Chrome-style window redrawing (a title that changes several
        /// times a second, say) keeps it polling, which can take a third
        /// of a core.
        case external
    }
}

/// A main-thread task for ``CefRuntime/postChromiumTimer(after:_:)``.
private final class CefTimerTask: @unchecked Sendable {
    let delayMilliseconds: Int64
    let body: @MainActor () -> Void

    init(delayMilliseconds: Int64, body: @escaping @MainActor () -> Void) {
        self.delayMilliseconds = delayMilliseconds
        self.body = body
    }

    /// Posts `run` to Chromium's main thread.
    func post(after milliseconds: Int64, _ run: @escaping @convention(c) (UnsafeMutablePointer<cef_task_t>?) -> Void) {
        let task = cefAllocate(cef_task_t.self, owner: self)
        task.pointee.execute = run
        _ = cef_post_delayed_task(TID_UI, task, milliseconds)
    }
}

extension CefRuntime {
    /// Runs `body` on the main thread `delay` from now, as a timer of
    /// Chromium's own: posted from inside a Chromium main-thread task, the
    /// way Chromium's code sets its timers. For measuring how late such
    /// timers run under each ``MessageLoop``.
    @_spi(Testing) public func postChromiumTimer(after delay: Duration, _ body: @escaping @MainActor () -> Void) {
        let milliseconds = Int64(Double(delay.components.seconds) * 1000
            + Double(delay.components.attoseconds) / 1e15)
        let timer = CefTimerTask(delayMilliseconds: milliseconds, body: body)
        timer.post(after: 0) { task in
            guard let timer = cefOwner(CefTimerTask.self, task) else { return }
            timer.post(after: timer.delayMilliseconds) { task in
                guard let timer = cefOwner(CefTimerTask.self, task) else { return }
                MainActor.assumeIsolated { timer.body() }
            }
        }
    }
}
