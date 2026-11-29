extension CefRuntime {
    /// Which loop runs Chromium's main-thread work inside the app's run
    /// loop. Set it in ``CefRuntime/Configuration/messageLoop``.
    ///
    /// Both run Chromium on the main thread, beside SwiftUI and AppKit, and
    /// keep it running during menus, window drags and modal sessions.
    public enum MessageLoop: Sendable, Equatable {
        /// CEF's external message pump (`cef_do_message_loop_work`), run
        /// from a run loop timer at the times Chromium asks for. The
        /// default.
        ///
        /// Each call runs Chromium's due tasks and does not return while
        /// another is due within 10 ms: it polls the queue until then. A
        /// page that keeps a Chrome-style window redrawing (a title that
        /// changes several times a second, say) keeps it polling, which can
        /// take a third of a core.
        case external

        /// Chromium's own message loop (`cef_run_message_loop`), as Chrome
        /// runs it: Chromium wakes the main thread through run loop sources
        /// and a timer of its own, at the time each task is due, and never
        /// polls.
        ///
        /// CefKit starts it once the app's run loop is running, from inside
        /// that loop; it then takes the app's events in the default run
        /// loop mode, as `-[NSApplication run]` does, until the app quits.
        /// Quitting goes through `terminate:` as before: CefKit closes the
        /// pages, ends Chromium's loop, shuts Chromium down, then lets the
        /// app terminate. An app that calls `-[NSApplication stop:]` to end
        /// its run loop should not use it.
        case chromium
    }
}
