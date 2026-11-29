import CefKit
import Foundation

/// Chromium's lifecycle state of every tab, for a browser's own memory
/// screen: what `chrome://discards` lists.
///
/// ```swift
/// for tab in try await CefTabLifecycle.tabs() where tab.state == .discarded {
///     print(tab.title, tab.discardCount)
/// }
/// ```
///
/// Every page with a Chromium tab is listed: Chrome-style pages and the
/// tabs of ``CefChromeWindow``s, of every profile. Alloy-style pages
/// (`CefWebView`) have no tab and are not. A tab is named by its address
/// and title only; Chromium numbers the list afresh on every call. To
/// discard a page use ``CefPage/discard()``, which also checks CefKit's
/// own reasons to keep it. Memory per process is
/// ``CefTaskManager``'s.
///
/// Calls go to `discards.mojom.DetailsProvider` in a hidden service host of
/// the default profile.
@MainActor
public enum CefTabLifecycle {
    /// A tab and its lifecycle.
    public struct Tab: Sendable, Hashable {
        /// Where Chromium has a tab in its lifecycle.
        public enum State: Sendable, Hashable {
            /// Running.
            case active
            /// Frozen: its scripts and timers do not run.
            case frozen
            /// Discarded to free memory: it loads again when shown.
            case discarded
        }

        /// Whether the tab can be seen.
        public enum Visibility: Sendable, Hashable {
            case visible, occluded, hidden
        }

        public var url: URL?
        public var title: String
        public var state: State
        public var visibility: Visibility
        public var isLoading: Bool
        /// Whether it has keyboard focus.
        public var isFocused: Bool
        /// How often Chromium has discarded it.
        public var discardCount: Int
        /// Whether Chromium's own policies (Memory Saver, memory pressure)
        /// may discard it.
        public var isAutoDiscardable: Bool
        /// Whether Chromium would discard it now, and its reasons not to.
        public var canDiscard: Bool
        /// Chromium's reasons to keep it (`Tab is playing audio`, …).
        public var reasonsNotToDiscard: [String]
        /// Chromium's order of usefulness, 1 for the most useful tab: its
        /// policies discard from the other end.
        public var utilityRank: Int
        /// How long ago the tab was last active.
        public var lastActive: Duration
        /// Chromium's site engagement score for its site, from 0 to 100.
        public var siteEngagement: Double

        /// Creates a value of your own, for previews and tests.
        public init(
            url: URL?, title: String, state: State = .active, visibility: Visibility = .hidden, isLoading: Bool = false,
            isFocused: Bool = false, discardCount: Int = 0, isAutoDiscardable: Bool = true, canDiscard: Bool = false,
            reasonsNotToDiscard: [String] = [], utilityRank: Int = 1, lastActive: Duration = .zero, siteEngagement: Double = 0
        ) {
            self.url = url
            self.title = title
            self.state = state
            self.visibility = visibility
            self.isLoading = isLoading
            self.isFocused = isFocused
            self.discardCount = discardCount
            self.isAutoDiscardable = isAutoDiscardable
            self.canDiscard = canDiscard
            self.reasonsNotToDiscard = reasonsNotToDiscard
            self.utilityRank = utilityRank
            self.lastActive = lastActive
            self.siteEngagement = siteEngagement
        }
    }

    /// Every tab, as Chromium's lifecycle units report them. The service
    /// host's own page is left out.
    public static func tabs() async throws -> [Tab] {
        try await CefProfile.default.serviceHosts.call(module, """
            p => p.getTabDiscardsInfo().then(r => r.infos
              .filter(i => !i.tabUrl.startsWith('chrome://discards/'))
              .map(i => ({
                url: i.tabUrl, title: i.title, state: i.state, visibility: i.visibility, loading: i.loadingState === 1,
                focused: !!i.hasFocus, discards: i.discardCount, auto: !!i.isAutoDiscardable, can: !!i.canDiscard,
                reasons: i.cannotDiscardReasons ?? [], rank: i.utilityRank, lastActive: Number(i.lastActiveSeconds),
                engagement: i.siteEngagementScore ?? 0,
              })))
            """, as: [Record].self, timeout: .seconds(10), isIdempotent: true)
            .map(\.tab)
    }

    static let module = CefServiceHost.Module(
        name: "tab-lifecycle", hosts: [.discards],
        setup: """
            async () => (await import('chrome://discards/discards.mojom-webui.js')).DetailsProvider.getRemote()
            """)

    private struct Record: Decodable {
        var url: String
        var title: String
        var state: Int
        var visibility: Int
        var loading: Bool
        var focused: Bool
        var discards: Int
        var auto: Bool
        var can: Bool
        var reasons: [String]
        var rank: Int
        var lastActive: Double
        var engagement: Double

        var tab: Tab {
            // `mojom::LifecycleUnitState` and `content::Visibility`.
            let state: Tab.State = switch state {
            case 3: .frozen
            case 5: .discarded
            default: .active
            }
            let visibility: Tab.Visibility = switch visibility {
            case 2: .visible
            case 1: .occluded
            default: .hidden
            }
            return Tab(
                url: URL(string: url), title: title, state: state, visibility: visibility, isLoading: loading,
                isFocused: focused, discardCount: discards, isAutoDiscardable: auto, canDiscard: can,
                reasonsNotToDiscard: reasons, utilityRank: rank, lastActive: .seconds(lastActive), siteEngagement: engagement)
        }
    }
}
