import AppKit
import Foundation

/// An `NSView` showing a windowed page: Chromium's own native view is
/// added as a subview and kept sized to fill it. Chromium handles input,
/// IME and accessibility itself.
///
/// Use it for pages whose ``CefPage/Configuration/rendering`` is
/// `.windowed` (the default). Chromium creates the page once the view is
/// in a window. The view never closes its page: call
/// ``CefPage/close(force:)`` when you are done with it.
///
/// ```swift
/// let page = CefPage(url: URL(string: "https://example.com")!)
/// window.contentView = CefWindowedPageView(page: page)
/// ```
///
/// `CefWebView` in CefSwiftUI hosts its windowed pages in this view.
@MainActor
public final class CefWindowedPageView: NSView {

    /// The page shown in this view. Assigning a page that is already
    /// live moves its native view here; assigning `nil` removes it. The
    /// page assigned before, if still waiting for its profile, is not
    /// created here later.
    ///
    /// It becomes nil when the page moves to another host
    /// (``CefPage/host(windowedIn:)``, another view's `page`) or is
    /// withdrawn from this one (``CefPage/stopHosting(in:)``): a
    /// page shows in one place at a time, and this view no longer
    /// claims its swipes, takes focus for it or hosts it again when it
    /// returns to a window.
    public var page: CefPage? {
        didSet {
            guard page !== oldValue else { return }
            pageDidChange(from: oldValue)
        }
    }

    private var swipeMonitor: Any?
    private var dragMonitor: Any?

    /// Whether ``tearDown()`` closes the page. `CefWebView(url:)` sets
    /// this for the page it owns.
    package var closesPageOnTeardown = false
    private var isTornDown = false

    /// Creates a view showing `page`.
    public init(page: CefPage) {
        self.page = page
        super.init(frame: .zero)
        // The canvas until Chromium's view paints, and where a resize
        // uncovers the view before Chromium's catches up.
        wantsLayer = true
        // Chromium's frame, a frame or two behind an animated size, never
        // draws over the view's neighbours.
        layer?.masksToBounds = true
        pageDidChange(from: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func pageDidChange(from oldValue: CefPage?) {
        // Its native view leaves, and one still waiting for its profile is
        // not created here later.
        oldValue?.stopHosting(in: self)
        layer?.backgroundColor = page?.hostBackgroundColor
        hostPageIfPossible()
        updateSwipeMonitor()
        updateDragMonitor()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Chromium creates a windowed page only in a window; back in
        // one, the view asks again.
        if window == nil { page?.cancelDeferredCreation(in: self) }
        hostPageIfPossible()
        updateSwipeMonitor()
        updateDragMonitor()
    }

    /// Chromium's view takes mouse-downs directly, so a drag that starts
    /// in a region the page marks `-webkit-app-region: drag` is claimed
    /// before it sees it, and moves the window.
    private func updateDragMonitor() {
        let wantsMonitor = !isTornDown && window != nil && page != nil
        guard wantsMonitor != (dragMonitor != nil) else { return }
        if let dragMonitor {
            NSEvent.removeMonitor(dragMonitor)
            self.dragMonitor = nil
            return
        }
        dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            nonisolated(unsafe) let event = event
            let claimed = MainActor.assumeIsolated { () -> Bool in
                guard let self, let page = self.page, !page.draggableRegions.isEmpty,
                      let window = self.window, event.window === window, !self.isHiddenOrHasHiddenAncestor
                else { return false }
                let point = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(point) else { return false }
                // Regions are in the page's coordinates, top-left origin.
                let pagePoint = CGPoint(x: point.x, y: self.isFlipped ? point.y : self.bounds.height - point.y)
                return page.handleWindowDrag(event, at: pagePoint)
            }
            return claimed ? nil : event
        }
    }

    /// Chromium's view takes scroll events directly, so swipes are claimed
    /// before it sees them, while the view is in a window and the page
    /// allows them.
    private func updateSwipeMonitor() {
        let wantsMonitor = !isTornDown && window != nil
            && page?.configuration.allowsBackForwardNavigationGestures == true
        guard wantsMonitor != (swipeMonitor != nil) else { return }
        if let swipeMonitor {
            NSEvent.removeMonitor(swipeMonitor)
            self.swipeMonitor = nil
            return
        }
        swipeMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .swipe]) { [weak self] event in
            nonisolated(unsafe) let event = event
            let claimed = MainActor.assumeIsolated { () -> Bool in
                guard let self, let page = self.page, let window = self.window, event.window === window,
                      !self.isHiddenOrHasHiddenAncestor,
                      self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                else { return false }
                if event.type == .swipe {
                    return page.handleNavigationSwipe(event)
                }
                return page.beginHistorySwipeIfNeeded(with: event)
            }
            return claimed ? nil : event
        }
    }

    public override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        if let native = page?.nativeView, native.superview === self { layoutChromiumView(native) }
    }

    /// Sizes Chromium's view to fill this one in whole points, its top
    /// edge on this view's, the fraction past the bottom and trailing
    /// edges clipped; while the view grows, ahead of it.
    ///
    /// Chromium's view keeps the layer that holds its frames sized with
    /// Core Animation's autoresizing, which rounds each change of size: at
    /// the fractional sizes an animation gives a view on every refresh the
    /// rounding adds up, a few points per spring, and that layer ends up
    /// larger than the view, so the page shows shifted up, cut off at the
    /// top, with its background along the bottom. Whole sizes resize it
    /// exactly.
    ///
    /// A windowed page's frame of a new size comes back from the renderer
    /// a few refreshes after the view has it, and until it does Chromium
    /// fills the rest of its view with the page's background color: white
    /// bars along the trailing and bottom edges while an animation grows
    /// the view, up to 90 points wide in a spring (SelfTest
    /// `resizeEdges`). So while the view grows, Chromium's view is sized
    /// to where the view will be ``growthLead`` later, at the rate it is
    /// growing, and clipped: the frame that arrives then covers the view.
    /// Once the size stops changing, Chromium's view is sized to the view
    /// exactly, so the page settles at the view's size.
    ///
    /// The first refreshes of a growth come before any frame of a larger
    /// size can: for those, ``CefWindowedGrowthCover`` shows the frame
    /// from before it, stretched over the view.
    func layoutChromiumView(_ native: NSView) {
        // A growth that starts from rest, or after shrinking: Chromium's
        // frame then covers the view.
        let wasGrowing = growthRate.width > 0 || growthRate.height > 0
        let lead = growthAhead()
        let size = CGSize(width: (bounds.width + lead.width).rounded(.up), height: (bounds.height + lead.height).rounded(.up))
        let frame = CGRect(x: 0, y: isFlipped ? 0 : bounds.height - size.height, width: size.width, height: size.height)
        if lead != .zero, !wasGrowing, !growthCover.cover(self, with: native) {
            startStretch(from: native.frame.size)
        }
        if native.frame != frame { native.frame = frame }
        growthCover.layout(in: self)
        applyStretch(to: native)
        if lead != .zero { settleAfterGrowth() }
    }

    public override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        if subview === page?.nativeView { growthCover.uncover() }
    }

    /// How far ahead of a growing view Chromium's view is sized: about
    /// the time a frame takes to come back at a new size, measured at 40
    /// to 60 ms, with a margin.
    static let growthLead: TimeInterval = 0.15

    private let growthCover = CefWindowedGrowthCover()

    /// While a growth starts and Chromium's frame is not a surface the
    /// cover can show (the remote Core Animation API presents it from the
    /// GPU process): the size Chromium's view had at rest. Its frame keeps
    /// that size's content at its top-left corner until frames at the new
    /// size arrive, and the rest is the page's background color; for
    /// ``CefWindowedGrowthCover/duration`` that corner is stretched over
    /// the view, as the cover stretches the frame itself.
    private var stretchRest: CGSize?
    private var stretchGeneration = 0

    private func startStretch(from rest: CGSize) {
        guard rest.width > 0, rest.height > 0 else { return }
        stretchRest = rest
        stretchGeneration += 1
        let generation = stretchGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + CefWindowedGrowthCover.duration) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.stretchGeneration == generation else { return }
                self.stretchRest = nil
                if let native = self.page?.nativeView, native.superview === self { self.applyStretch(to: native) }
            }
        }
    }

    /// Scales Chromium's layers so its at-rest corner fills the view, its
    /// top-left corner fixed; identity once the stretch ends.
    private func applyStretch(to native: NSView) {
        guard let layer = native.layer else { return }
        var transform = CATransform3DIdentity
        if let rest = stretchRest {
            let scale = CGSize(width: max(bounds.width / rest.width, 1), height: max(bounds.height / rest.height, 1))
            // The top-left corner in the layer's own coordinates.
            let top = layer.isGeometryFlipped ? layer.bounds.minY : layer.bounds.maxY
            let fixed = CGPoint(x: layer.bounds.minX, y: top)
            transform = CATransform3DMakeTranslation(fixed.x, fixed.y, 0)
            transform = CATransform3DScale(transform, scale.width, scale.height, 1)
            transform = CATransform3DTranslate(transform, -fixed.x, -fixed.y, 0)
        }
        guard !CATransform3DEqualToTransform(layer.sublayerTransform, transform) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayerTransform = transform
        CATransaction.commit()
    }

    /// The view's size when last measured, for the rate it grows at.
    private var sizeSample: (size: CGSize, time: TimeInterval)?
    private var growthRate = CGSize.zero
    private var growthAcceleration = CGSize.zero
    private var settleGeneration = 0

    /// How much larger than the view to size Chromium's view now: where
    /// the view will be ``growthLead`` later, at its rate and
    /// acceleration (a spring starts at rest and speeds up).
    private func growthAhead() -> CGSize {
        let now = ProcessInfo.processInfo.systemUptime
        let size = bounds.size
        guard let sample = sizeSample else {
            sizeSample = (size, now)
            return .zero
        }
        // Several changes can come within one refresh: rates are taken
        // over a few milliseconds at least. A change after a pause is
        // taken as one refresh's worth.
        var elapsed = now - sample.time
        guard elapsed >= 0.004 else { return lead(at: size) }
        if elapsed > 0.1 { elapsed = 1.0 / 60 }
        let rate = CGSize(
            width: (size.width - sample.size.width) / elapsed, height: (size.height - sample.size.height) / elapsed)
        growthAcceleration = CGSize(
            width: (rate.width - growthRate.width) / elapsed, height: (rate.height - growthRate.height) / elapsed)
        growthRate = rate
        sizeSample = (size, now)
        return lead(at: size)
    }

    private func lead(at size: CGSize) -> CGSize {
        let time = Self.growthLead
        func ahead(_ rate: CGFloat, _ acceleration: CGFloat, _ length: CGFloat) -> CGFloat {
            // Only growth: a shrinking view clips the larger frame it has.
            // At least a few points, for a slow growth whose rate is
            // measured over steps of a fraction of a point; at most half
            // the view again, whatever an animation's rate.
            guard rate > 0 else { return 0 }
            return min(max(rate * time + max(acceleration, 0) * time * time / 2, 4), length / 2)
        }
        return CGSize(
            width: ahead(growthRate.width, growthAcceleration.width, size.width),
            height: ahead(growthRate.height, growthAcceleration.height, size.height))
    }

    /// How long a size has to hold before Chromium's view is sized to the
    /// view exactly: longer than a refresh the main thread misses while an
    /// animation runs, which would otherwise end the lead in the middle of
    /// it.
    static let settleDelay: TimeInterval = 0.1

    /// Sizes Chromium's view to the view exactly once its size has held
    /// for ``settleDelay``.
    private func settleAfterGrowth() {
        settleGeneration += 1
        let generation = settleGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.settleGeneration == generation else { return }
                // The next change, after this pause, starts from here.
                self.sizeSample = (self.bounds.size, ProcessInfo.processInfo.systemUptime)
                self.growthRate = .zero
                self.growthAcceleration = .zero
                if let native = self.page?.nativeView, native.superview === self { self.layoutChromiumView(native) }
            }
        }
    }

    /// A discarded page comes back when its view is shown again.
    public override func viewDidUnhide() {
        super.viewDidUnhide()
        hostPageIfPossible()
    }

    /// `page` now shows elsewhere, or was withdrawn from this view.
    func pageDidStopHosting(_ page: CefPage) {
        guard self.page === page else { return }
        self.page = nil
    }

    /// Chromium can only create a windowed page inside a window, so
    /// hosting waits until the view is in one.
    private func hostPageIfPossible() {
        guard !isTornDown, window != nil, let page else { return }
        page.host(windowedIn: self)
    }

    // MARK: Focus

    /// The view stands in the window's key-view loop for its page, so Tab
    /// and Shift-Tab from the app's controls reach it.
    public override var acceptsFirstResponder: Bool {
        page?.state == .live && page?.nativeView?.superview === self
    }

    /// Selected through the key-view loop, it hands focus to the page and
    /// focuses the page's first element (Tab) or last (Shift-Tab).
    public override func becomeFirstResponder() -> Bool {
        guard let page, super.becomeFirstResponder() else { return false }
        let direction = window?.keyViewSelectionDirection ?? .directSelection
        let selectedIn = window
        // Once AppKit has finished selecting this view, and only if it is
        // still selected, in the same window, for the same page: focus
        // that moved on meanwhile must not be taken back.
        DispatchQueue.main.async { [weak self, weak page] in
            guard let self, let page, let window = self.window, window === selectedIn,
                  window.firstResponder === self, self.page === page, page.state == .live
            else { return }
            page.hostViewDidBecomeKey(selecting: direction)
        }
        return true
    }

    /// Stops hosting for good: removes the swipe monitor, closes the page
    /// if ``closesPageOnTeardown`` is set, and clears ``page``.
    package func tearDown() {
        guard !isTornDown else { return }
        isTornDown = true
        updateSwipeMonitor()
        updateDragMonitor()
        if closesPageOnTeardown {
            page?.close(force: true)
        }
        page = nil
    }
}
