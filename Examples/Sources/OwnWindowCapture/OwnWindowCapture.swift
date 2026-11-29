import AppKit
import CoreMedia
import ImageIO
import ScreenCaptureKit
import VideoToolbox

/// Pictures of this app's own windows as the window server composites
/// them, for the examples' screenshots and SelfTest's on-screen checks.
///
/// A picture a process takes of its own window in process
/// (`CGWindowListCreateImage`) leaves out what other processes draw into
/// it: with Chromium's remote Core Animation API, every page Chromium draws
/// itself comes from its GPU process. ScreenCaptureKit composites the
/// window as the screen shows it. It needs Screen Recording permission;
/// without it every call returns nil (or throws ``Failure/notPermitted``)
/// and never asks.
///
/// Only windows this process owns are ever captured: each call looks the
/// window up by its number among ScreenCaptureKit's windows and checks
/// that its owning application is this process. Never the display, never
/// another app's window.
public enum OwnWindowCapture {
    public enum Failure: Error, CustomStringConvertible {
        case notPermitted
        case notOwnWindow
        case unavailable(String)

        public var description: String {
            switch self {
            case .notPermitted: "Screen Recording permission is not granted"
            case .notOwnWindow: "the window is not one of this app's on-screen windows"
            case .unavailable(let reason): reason
            }
        }
    }

    /// Whether this process may take pictures of its windows. Never prompts.
    public static var isPermitted: Bool { CGPreflightScreenCaptureAccess() }

    /// Why pictures are unavailable, for a check's skip reason; nil when
    /// they are available.
    public static var unavailableReason: String? {
        isPermitted ? nil
            : "no picture of the window: Screen Recording permission is not granted to this app or the terminal that started it"
    }

    /// One picture of `windowNumber`, a window of this process, at its
    /// backing scale; nil when it cannot be taken.
    public static func image(windowNumber: Int) async -> CGImage? {
        guard isPermitted, windowNumber > 0 else { return nil }
        if let image = try? await screenshot(windowNumber: CGWindowID(windowNumber)) { return image }
        return fallbackImage(windowNumber: windowNumber)
    }

    @MainActor
    public static func image(of window: NSWindow) async -> CGImage? {
        await image(windowNumber: window.windowNumber)
    }

    /// The filter and configuration that capture `windowNumber` alone, after
    /// checking it belongs to this process.
    static func filter(windowNumber: CGWindowID) async throws -> (SCContentFilter, SCStreamConfiguration) {
        guard isPermitted else { throw Failure.notPermitted }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let pid = ProcessInfo.processInfo.processIdentifier
        guard let window = content.windows.first(where: {
            $0.windowID == windowNumber && $0.owningApplication?.processID == pid
        }) else { throw Failure.notOwnWindow }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = max(1, Int((filter.contentRect.width * scale).rounded()))
        configuration.height = max(1, Int((filter.contentRect.height * scale).rounded()))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.capturesAudio = false
        return (filter, configuration)
    }

    private static func screenshot(windowNumber: CGWindowID) async throws -> CGImage {
        let (filter, configuration) = try await filter(windowNumber: windowNumber)
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }

    /// `screencapture -l` of the window, in a process of its own, when
    /// ScreenCaptureKit gives nothing; the window is checked to be this
    /// process's first.
    private static func fallbackImage(windowNumber: Int) -> CGImage? {
        let windows = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(windowNumber)) as? [[String: Any]]
        guard let owner = windows?.first?[kCGWindowOwnerPID as String] as? Int32,
              owner == ProcessInfo.processInfo.processIdentifier
        else { return nil }
        let file = FileManager.default.temporaryDirectory.appending(path: "own-window-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -x: no sound; -o: no shadow; -l: this one window.
        capture.arguments = ["-x", "-o", "-l", String(windowNumber), file.path]
        guard (try? capture.run()) != nil else { return nil }
        capture.waitUntilExit()
        // Read now: the image decodes lazily, and the file goes on return.
        guard capture.terminationStatus == 0, let data = try? Data(contentsOf: file),
              let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Writes `image` as a PNG.
    public static func writePNG(_ image: CGImage, to url: URL) {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }

    /// Every new frame of one of this process's windows, at the display's
    /// rate, delivered on a queue of its own: what the screen showed of
    /// it, frame by frame.
    public final class Film: NSObject, SCStreamOutput, @unchecked Sendable {
        private let handler: @Sendable (CGImage) -> Void
        private let queue = DispatchQueue(label: "OwnWindowCapture.Film", qos: .userInitiated)
        private var stream: SCStream?

        private init(handler: @escaping @Sendable (CGImage) -> Void) {
            self.handler = handler
        }

        /// Starts filming `windowNumber`; `handler` gets each frame that
        /// changed. Throws when no picture can be taken.
        public static func start(
            windowNumber: Int, handler: @escaping @Sendable (CGImage) -> Void
        ) async throws -> Film {
            let (filter, configuration) = try await OwnWindowCapture.filter(windowNumber: CGWindowID(windowNumber))
            // No more often than the display refreshes: the window
            // server composites no more than that.
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
            configuration.queueDepth = 6
            let film = Film(handler: handler)
            let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
            try stream.addStreamOutput(film, type: .screen, sampleHandlerQueue: film.queue)
            try await stream.startCapture()
            film.stream = stream
            return film
        }

        public func stop() async {
            try? await stream?.stopCapture()
            stream = nil
            // Frames already queued are handled before this returns.
            queue.sync {}
        }

        public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen, sampleBuffer.isValid, Self.isComplete(sampleBuffer),
                  let pixels = sampleBuffer.imageBuffer
            else { return }
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
            if let image { handler(image) }
        }

        /// A frame with new content, not a repeat of the last one.
        private static func isComplete(_ sampleBuffer: CMSampleBuffer) -> Bool {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: raw)
            else { return false }
            return status == .complete
        }
    }
}
