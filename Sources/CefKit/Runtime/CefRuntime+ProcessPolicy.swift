import Foundation

extension CefRuntime {
    /// How Chromium trades memory for speed and resilience: how many helper
    /// processes it keeps running for the app.
    ///
    /// Set it with ``CefRuntime/Configuration/processPolicy``. ``CefRuntime/Configuration/embedded``
    /// uses ``onDemand``; ``CefRuntime/Configuration/chrome`` and the default
    /// configuration use ``automatic``. The guide lists measured savings.
    public enum ProcessPolicy: Sendable, Equatable {
        /// Chromium's own behavior. Besides the renderer of each page, Chromium
        /// keeps a spare renderer process running, so that a page from a new
        /// site, or a new page, does not wait for one to start.
        case automatic

        /// Renderer processes start only when a page needs one. Saves the
        /// spare renderer, one process and about 13 MB. A page from a site
        /// that has no renderer yet, and each new page, waits for its
        /// renderer to start, about 40 ms on an M3. Suits apps that show their
        /// own content.
        case onDemand

        /// As ``onDemand``, and Chromium's network service runs inside the app's
        /// process instead of a helper process of its own. Saves another
        /// process and about 6 MB. A crash in the network service then ends
        /// the app, where Chromium would otherwise restart the service, and the
        /// code that parses network data shares the app's memory. Suits apps
        /// that load only their own or trusted content.
        case minimal

        /// The features this policy turns on and off.
        var features: (enabled: Set<String>, disabled: Set<String>) {
            switch self {
            case .automatic:
                return ([], [])
            case .onDemand:
                return ([], ["SpareRendererForSitePerProcess"])
            case .minimal:
                return (["NetworkServiceInProcess2"], ["SpareRendererForSitePerProcess"])
            }
        }
    }
}

extension CefRuntime {
    /// How many hidden pages keep their last frame, and with it the tiles
    /// their renderer drew, in the GPU process; set it with
    /// ``CefRuntime/Configuration/savedFrames``.
    ///
    /// A page that comes back on screen with its frame saved — a tab
    /// selected again, a window shown — shows it at once; without, it
    /// shows once its renderer has drawn again, a frame or two later.
    /// Each saved frame holds about as much memory as a window's worth of
    /// pixels: 18 MiB for a 1200 × 1000 window at 2x.
    public enum SavedFrames: Sendable, Equatable {
        /// Chromium's choice: up to 10 frames, the visible ones included,
        /// fewer as memory runs short (`ScalableFrameEviction`). Measured
        /// with 16 tabs, the GPU process held 298 MiB.
        case automatic
        /// At most 5 frames, the visible ones included, and fewer as
        /// memory runs short: the four pages last hidden come back at once.
        /// Measured with 16 tabs, the GPU process held 207 MiB. The default.
        case limited

        /// Chromium's feature that scales the limit with available memory.
        static let scalableFeature = "ScalableFrameEviction"
    }
}

extension CefRuntime.Configuration {
    /// Chromium's feature for notifications through macOS's notification
    /// center; see ``Services/systemNotifications``.
    static let systemNotificationsFeature = "SystemNotifications"

    /// V8's limit-based memory reducer (`--memory-reducer-limit-based`,
    /// as a `V8Flag_` feature), on in every configuration. V8's own
    /// default waits 30 s after a page has loaded, then repeats until the
    /// page allocates little, before it collects a heap the page no longer
    /// grows; the limit-based reducer collects 8 s after load, as Chrome
    /// for Testing does (its field-trial configuration turns the flag on).
    /// The work is the same; it lands while the page is still busy
    /// instead of half a minute into idle. Listing it in
    /// ``disabledFeatures`` restores V8's default.
    static let limitBasedMemoryReducerFeature = "V8Flag_memory_reducer_limit_based"

    /// The features to pass to Chromium: ``enabledFeatures`` and
    /// ``disabledFeatures`` with the memory policy's and the services'. A
    /// feature the app names itself wins over their choice.
    var chromiumFeatures: (enabled: Set<String>, disabled: Set<String>) {
        var policy = processPolicy.features
        if services.systemNotifications == .disabled {
            policy.disabled.insert(Self.systemNotificationsFeature)
        }
        if savedFrames == .limited {
            policy.disabled.insert(CefRuntime.SavedFrames.scalableFeature)
        }
        policy.enabled.insert(Self.limitBasedMemoryReducerFeature)
        return (
            enabledFeatures.union(policy.enabled.subtracting(disabledFeatures)),
            disabledFeatures.union(policy.disabled.subtracting(enabledFeatures))
        )
    }
}
