import AppKit
import CefKit
import CefSwiftUI
import SwiftUI

/// What the window server shows of a page while SwiftUI animates its size:
/// the page, edge to edge, on every frame, and never the page's canvas in
/// a bar along an edge.
///
/// A green page sits on a blue backdrop. While a spring grows and shrinks
/// the page's frame, anchored at its top-left corner and then at its
/// bottom-right one, a thread of its own takes pictures of the test's
/// window (no screen-recording permission needed) as fast as it can, about
/// 60 a second, and reads a row and a column through the page. White
/// between the green page and the blue backdrop is the page's canvas
/// where its frame does not reach: before `CefWindowedPageView` sized
/// Chromium's view ahead of a growing view, a windowed page showed such
/// bars along its trailing and bottom edges on a quarter of the pictures,
/// up to 90 points wide. A bar of one point (two pixels) is allowed: at
/// the slow end of a spring's bounce Chromium's frame can trail by that
/// much.
extension SelfTest {
    static func resizeEdgeChecks() async {
        for kind in [ResizeEdgeStage.Kind.windowed, .offscreen] {
            for anchor in [ResizeEdgeStage.Anchor.topLeading, .bottomTrailing] {
                let name = "resize edges (\(kind), anchored \(anchor))"
                guard let stage = await ResizeEdgeStage(kind, anchor: anchor) else {
                    check("\(name): the page loads", false)
                    continue
                }
                defer { stage.close() }
                guard await isOnScreen(stage.window) else {
                    skip(name, because: notOnScreen, .environment)
                    continue
                }
                var tally = ResizeEdgeTally()
                for _ in 0..<3 {
                    if let more = await stage.measure() { tally.add(more) }
                }
                guard tally.pictures > 0 else {
                    skip(name, because: "the window server gives no picture of this process's window here", .environment)
                    continue
                }
                let title = "\(name): no white bar along an edge on any picture taken during a spring resize"
                if SelfTestReport.isVirtualMachine, tally.framesWithBars > 0, tally.isWithinVirtualMachineNoise {
                    skip(title, because: "macOS runs in a virtual machine, which renders in software and lets " +
                         "frames trail a growing view: \(tally.summary)", .environment)
                } else {
                    check(title, tally.framesWithBars == 0 && tally.noPage == 0, detail: tally.summary)
                }
            }
        }
    }
}

/// One measurement: pictures taken and what their edges showed.
struct ResizeEdgeTally: Sendable {
    var pictures = 0
    var framesWithBars = 0
    var left = 0, right = 0, top = 0, bottom = 0, inside = 0
    var widest = 0
    /// White runs this wide, in pixels, do not count.
    static let widestAllowed = 2
    var noPage = 0

    mutating func add(_ other: ResizeEdgeTally) {
        pictures += other.pictures
        framesWithBars += other.framesWithBars
        left += other.left
        right += other.right
        top += other.top
        bottom += other.bottom
        inside += other.inside
        widest = max(widest, other.widest)
        noPage += other.noPage
    }

    /// Whether a virtual Mac's bars are its software rendering rather
    /// than a regression: the page always there, bars on at most 15 % of
    /// pictures. The regressions this guards against showed them on a
    /// quarter or more.
    var isWithinVirtualMachineNoise: Bool {
        noPage == 0 && framesWithBars * 100 <= pictures * 15
    }

    var summary: String {
        "\(framesWithBars) of \(pictures) pictures with a white bar (left \(left), right \(right), top \(top), bottom \(bottom), inside \(inside); widest white run \(widest) px); \(noPage) without the page"
    }
}

/// A window with one page in a SwiftUI frame that a spring resizes.
@MainActor
final class ResizeEdgeStage {
    enum Kind: CustomStringConvertible {
        case windowed, offscreen
        var description: String { self == .windowed ? "windowed" : "offscreen" }
    }

    /// The corner of the page that stays put.
    enum Anchor: CustomStringConvertible {
        case topLeading, bottomTrailing
        var description: String { self == .topLeading ? "top left" : "bottom right" }
    }

    @MainActor @Observable
    final class Model {
        var large = false
    }

    let anchor: Anchor

    let window: NSWindow
    let model = Model()
    let page: CefPage

    /// Green, edge to edge, whatever the size.
    /// The green is an image, not the background color: Chromium paints
    /// the area its frame does not reach in the page's background color,
    /// which stays white, as on most pages, whose color is on an element.
    static let pageURL = URL(string: "data:text/html,"
        + "<style>html{color-scheme:light;height:100vh;"
        + "background:linear-gradient(rgb(0,170,80),rgb(0,170,80))}</style><title>edges</title>")!

    init?(_ kind: Kind, anchor: Anchor) async {
        self.anchor = anchor
        window = NSWindow(
            contentRect: CGRect(x: 160, y: 160, width: 760, height: 560), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .floating
        var configuration = CefPage.Configuration()
        if kind == .offscreen { configuration.rendering = .offscreen(frameRate: 60) }
        page = CefPage(url: Self.pageURL, configuration: configuration)
        let model = model
        let page = page
        window.contentView = NSHostingView(rootView: ResizeEdgeView(model: model, anchor: anchor) { CefWebView(page) })
        window.makeKeyAndOrderFront(nil)
        guard await SelfTest.loaded(page, title: "edges") else { close(); return nil }
        try? await Task.sleep(for: .milliseconds(500))
        film = WindowFilm.start(window, name: "edges-\(kind)-\(anchor == .topLeading ? "tl" : "br")")
    }

    private var film: WindowFilm?

    func close() {
        film?.stop()
        page.close(force: true)
        window.contentView = nil
        window.close()
    }

    /// Springs the page larger and back, taking pictures all the while.
    func measure() async -> ResizeEdgeTally? {
        guard window.windowNumber > 0 else { return nil }
        let number = CGWindowID(window.windowNumber)
        let scale = window.backingScaleFactor
        // A row and a column 100 points in from the corner that stays
        // put cross the page at every size.
        let content = window.contentView?.frame.size ?? .zero
        let titleBar = window.frame.height - content.height
        let fromTop = anchor == .topLeading ? resizeEdgeInset + 100 : content.height - resizeEdgeInset - 100
        let fromLeft = anchor == .topLeading ? resizeEdgeInset + 100 : content.width - resizeEdgeInset - 100
        let row = Int((titleBar + fromTop) * scale)
        let column = Int(fromLeft * scale)
        let capture = ResizeEdgeCapture(window: number, row: row, column: column)
        capture.start()
        for _ in 0..<2 {
            withAnimation(.spring(duration: 0.5, bounce: 0.2)) { model.large.toggle() }
            try? await Task.sleep(for: .milliseconds(750))
        }
        return await capture.stop()
    }
}

/// How far the page's fixed corner is from the window's.
private let resizeEdgeInset: CGFloat = 30

private struct ResizeEdgeView<Page: View>: View {
    @Bindable var model: ResizeEdgeStage.Model
    let anchor: ResizeEdgeStage.Anchor
    let page: () -> Page

    var body: some View {
        ZStack(alignment: anchor == .topLeading ? .topLeading : .bottomTrailing) {
            Color(red: 0.15, green: 0.15, blue: 0.65)
            page()
                .frame(width: model.large ? 640 : 300, height: model.large ? 460 : 240)
                .padding(resizeEdgeInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: anchor == .topLeading ? .topLeading : .bottomTrailing)
    }
}

/// Pictures of a window on a thread of their own, so that taking them does
/// not hold the main thread that drives the animation.
final class ResizeEdgeCapture: @unchecked Sendable {
    private let window: CGWindowID
    private let row: Int
    private let column: Int
    private let lock = NSLock()
    private var running = true
    private var tally = ResizeEdgeTally()
    private var thread: Thread?
    private let done = DispatchSemaphore(value: 0)

    init(window: CGWindowID, row: Int, column: Int) {
        self.window = window
        self.row = row
        self.column = column
    }

    func start() {
        let thread = Thread { [self] in
            while lock.withLock({ running }) {
                autoreleasepool {
                    guard let image = Self.picture(of: window) else { return }
                    let result = Self.read(image, row: row, column: column)
                    lock.withLock { tally.add(result) }
                }
            }
            done.signal()
        }
        thread.qualityOfService = .userInitiated
        self.thread = thread
        thread.start()
    }

    func stop() async -> ResizeEdgeTally {
        lock.withLock { running = false }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { [done] in
                done.wait()
                continuation.resume()
            }
        }
        return lock.withLock { tally }
    }

    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// One pixel of a picture of `window`, top-left origin, in pixels.
    static func pixel(of window: CGWindowID, x: Int, y: Int) -> (Int, Int, Int)? {
        guard let image = picture(of: window), x >= 0, y >= 0, x < image.width, y < image.height,
              let crop = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))
        else { return nil }
        var data = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (Int(data[0]), Int(data[1]), Int(data[2]))
    }

    /// `CGWindowListCreateImage`, which the macOS 15 SDK keeps from Swift.
    static func picture(of window: CGWindowID) -> CGImage? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: CreateImage.self)
        // kCGWindowListOptionIncludingWindow, kCGWindowImageBoundsIgnoreFraming
        return create(.null, 1 << 3, window, 1 << 0)?.takeRetainedValue()
    }

    private enum Colour { case page, backdrop, white, other }

    private static func classify(_ r: Int, _ g: Int, _ b: Int) -> Colour {
        if r > 230 && g > 230 && b > 230 { return .white }
        if g > r + 60 && g > b + 30 { return .page }
        if b > r + 60 && b > g + 60 { return .backdrop }
        return .other
    }

    /// Reads a row and a column of `image`: white runs between the page and
    /// the backdrop are bars.
    private static func read(_ image: CGImage, row: Int, column: Int) -> ResizeEdgeTally {
        var tally = ResizeEdgeTally()
        tally.pictures = 1
        let width = image.width, height = image.height
        guard row < height, column < width else { return tally }
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return tally }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        func colour(_ x: Int, _ y: Int) -> Colour {
            let i = (y * width + x) * 4
            return classify(Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }
        let across = (0..<width).map { colour($0, row) }
        let down = (0..<height).map { colour(column, $0) }
        guard let firstX = across.firstIndex(of: .page), let lastX = across.lastIndex(of: .page),
              let firstY = down.firstIndex(of: .page), let lastY = down.lastIndex(of: .page)
        else {
            tally.noPage = 1
            return tally
        }
        // A run of white just outside the page's extent, before the backdrop.
        func whiteRun(_ line: [Colour], from start: Int, step: Int) -> Int {
            var i = start, run = 0
            while i >= 0, i < line.count, line[i] == .white || line[i] == .other {
                if line[i] == .white { run += 1 }
                i += step
            }
            return run
        }
        let runs = (
            left: whiteRun(across, from: firstX - 1, step: -1), right: whiteRun(across, from: lastX + 1, step: 1),
            top: whiteRun(down, from: firstY - 1, step: -1), bottom: whiteRun(down, from: lastY + 1, step: 1))
        // Inside the page too: a frame shifted within the view leaves white
        // between green.
        let insideAcross = across[firstX...lastX].filter { $0 == .white }.count
        let insideDown = down[firstY...lastY].filter { $0 == .white }.count
        // More than a point: see resizeEdgeChecks().
        let bar = ResizeEdgeTally.widestAllowed + 1
        if runs.left >= bar { tally.left = 1 }
        if runs.right >= bar { tally.right = 1 }
        if runs.top >= bar { tally.top = 1 }
        if runs.bottom >= bar { tally.bottom = 1 }
        if insideAcross >= bar || insideDown >= bar { tally.inside = 1 }
        let widest = max(runs.left, runs.right, runs.top, runs.bottom, insideAcross, insideDown)
        tally.widest = widest
        if widest >= bar { tally.framesWithBars = 1 }
        return tally
    }
}
