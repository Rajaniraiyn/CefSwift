import AppKit
import IOSurface
import QuartzCore

/// Chromium's frame from before a ``CefWindowedPageView`` started to grow,
/// stretched over the view for the first refreshes of the growth.
///
/// Chromium sizes its own frame to its view at once and fills what the
/// renderer has not drawn yet with the page's background color. Sizing
/// Chromium's view ahead of a growing view covers that from the third or
/// fourth refresh on, when frames laid out at the larger size arrive; the
/// first ones come before any can. This view shows the frame Chromium had
/// at rest, which has no such area, stretched to the view, as an offscreen
/// page shows its last frame during a resize, for ``duration``; then
/// Chromium's own frames show again. It takes no input: clicks reach
/// Chromium's view below it.
///
/// The frame is the surface in Chromium's layer. Frames Chromium presents
/// as a tree of layers (with video overlays, for example) or through the
/// remote Core Animation API (a `CALayerHost` of the GPU process's
/// context) have none; for those ``CefWindowedPageView`` stretches
/// Chromium's own layers instead.
@MainActor
final class CefWindowedGrowthCover: NSView {
    /// How long the cover stays: the time frames at a new size take to
    /// arrive, measured at 40 to 60 ms, with a margin.
    static let duration: TimeInterval = 0.12

    private var generation = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .resize
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    /// Covers `host` with the frame Chromium's view `native` shows now;
    /// false when that frame is not a surface in its layer.
    @discardableResult
    func cover(_ host: NSView, with native: NSView) -> Bool {
        guard !native.isHidden, let root = native.layer, let frameLayer = Self.surfaceLayer(in: root),
              let surface = frameLayer.contents
        else { return false }
        if superview !== host || host.subviews.last !== self {
            host.addSubview(self, positioned: .above, relativeTo: native)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = host.bounds
        layer?.contents = surface
        layer?.contentsRect = frameLayer.contentsRect
        isHidden = false
        CATransaction.commit()
        generation += 1
        let generation = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                self.uncover()
            }
        }
        return true
    }

    /// Keeps the cover over the whole of `host`.
    func layout(in host: NSView) {
        guard !isHidden, superview === host, frame != host.bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = host.bounds
        CATransaction.commit()
    }

    /// Shows Chromium's own frames again.
    func uncover() {
        guard !isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        isHidden = true
        // The surface goes back to Chromium.
        layer?.contents = nil
        CATransaction.commit()
    }

    /// The first layer under `root` whose contents are a surface.
    private static func surfaceLayer(in root: CALayer) -> CALayer? {
        if let contents = root.contents, CFGetTypeID(contents as CFTypeRef) == IOSurfaceGetTypeID() { return root }
        for sublayer in root.sublayers ?? [] {
            if let found = surfaceLayer(in: sublayer) { return found }
        }
        return nil
    }
}
