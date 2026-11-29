import AppKit
import Foundation

/// Applies what pages report for display, their titles and icons, at most
/// once per display frame, all pages together.
///
/// A page that sets `document.title` on a timer reports every change, and
/// each change of an observed property makes the views that show it update
/// and lay out again. Background tabs' timers run together (Chromium aligns
/// them to whole seconds), so their changes arrive in a burst; applied
/// together, a tab rail lays out once for the burst instead of once a tab.
/// The first change after a quiet frame applies on the next pass of the
/// main run loop, with no delay of its own; later ones wait for the next
/// frame. A page applies what is pending before its loading state changes,
/// so a title is there when a load is seen to finish.
@MainActor
final class CefDisplayUpdates {
    static let shared = CefDisplayUpdates()

    /// The shortest time between two updates.
    static let frameInterval: TimeInterval = 1.0 / 60

    private var pages: [CefPage] = []
    private var isScheduled = false
    private var lastFlush: TimeInterval = -.infinity

    /// `page` has something pending: it is applied with the next update.
    func schedule(_ page: CefPage) {
        if !page.isAwaitingDisplayUpdate {
            page.isAwaitingDisplayUpdate = true
            pages.append(page)
        }
        guard !isScheduled else { return }
        isScheduled = true
        let wait = lastFlush + Self.frameInterval - ProcessInfo.processInfo.systemUptime
        // Nothing to wait for: the next pass of the run loop, without a
        // timer, which would wake the process once more for each change.
        guard wait > 0 else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { CefDisplayUpdates.shared.flush() }
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            MainActor.assumeIsolated { CefDisplayUpdates.shared.flush() }
        }
    }

    /// Applies everything pending now.
    func flush() {
        isScheduled = false
        lastFlush = ProcessInfo.processInfo.systemUptime
        let due = pages
        pages = []
        for page in due { page.applyPendingDisplayUpdates() }
    }
}

extension CefPage {
    /// What the page reported for display and has not applied yet.
    struct PendingDisplay {
        var title: String?
        /// Set when an icon arrived: the image, or `nil` for none.
        var favicon: NSImage??

        var isEmpty: Bool { title == nil && favicon == nil }
    }

    /// Applies the title and icon the page reported since the last update.
    func applyPendingDisplayUpdates() {
        isAwaitingDisplayUpdate = false
        guard !pendingDisplay.isEmpty else { return }
        let pending = pendingDisplay
        pendingDisplay = PendingDisplay()
        if let title = pending.title, title != self.title { self.title = title }
        if let favicon = pending.favicon, favicon !== self.favicon { self.favicon = favicon }
    }

    /// Takes a title the page reported, for the next update.
    func takeTitle(_ title: String) {
        guard title != (pendingDisplay.title ?? self.title) else { return }
        pendingDisplay.title = title
        CefDisplayUpdates.shared.schedule(self)
    }

    /// Takes an icon that arrived, for the next update.
    func takeFavicon(_ image: NSImage?) {
        pendingDisplay.favicon = .some(image)
        CefDisplayUpdates.shared.schedule(self)
    }
}
