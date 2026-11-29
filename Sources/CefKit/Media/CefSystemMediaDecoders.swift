import CCef
import CefBase
import Foundation
import IOSurface

extension CefRuntime.Configuration.Services {
    /// Media that CEF's official builds cannot decode and pages play with
    /// the decoders macOS ships. **Experimental**; none by default.
    ///
    /// CEF's official builds have no AAC, AC-3, E-AC-3 or Apple Lossless
    /// decoder. With ``audio``, audio in those codecs plays in Chromium
    /// pages:
    ///
    /// - Media Source Extensions: `MediaSource.isTypeSupported` and
    ///   `addSourceBuffer` accept `audio/mp4` with `mp4a.40.2` (AAC-LC),
    ///   `mp4a.40.5` (HE-AAC), `mp4a.40.29` (HE-AAC v2), `mp4a.40.42`
    ///   (xHE-AAC), `mp4a.67`, `alac`, `ac-3` and `ec-3`. What the page
    ///   appends is decoded and played, losslessly, as FLAC through the
    ///   page's own native `MediaSource`.
    /// - `<audio>` and `<video>` whose source is an audio-only `.m4a`,
    ///   `.mp4` or `.aac` file the native player rejects, when the page
    ///   could read the file itself: same origin, or cross-origin with
    ///   `crossorigin` and CORS.
    ///
    /// With ``video``, H.264 and HEVC video plays too, decoded by
    /// VideoToolbox (in hardware) and handed to Chromium as VP9, which
    /// Chromium encodes with its own encoder in the page's renderer:
    ///
    /// - Media Source Extensions: `video/mp4` with `avc1`, `avc3`, `hvc1`
    ///   or `hev1`, alone or with one of the audio codecs above (with
    ///   ``audio``).
    /// - `<video>` whose source is an `.mp4`, `.m4v` or `.mov` file of
    ///   H.264 or HEVC (and AAC, with ``audio``) the native player
    ///   rejects, under the same origin rule as audio.
    ///
    /// Decoding happens in CefSwift's media service, an XPC service in the
    /// App Sandbox that `cef bundle` adds to apps listing the
    /// `systemMediaDecoders` capability in `cefapp.json`; without the
    /// service the option does nothing and pages see what they would
    /// without it. Encrypted media (EME) and cross-origin files without
    /// CORS play as without the option: not at all. The guide's "System
    /// media decoders" lists what a page can observe and what video costs.
    public struct SystemMediaDecoders: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        /// AAC, AC-3, E-AC-3 and Apple Lossless audio, as described above.
        public static let audio = SystemMediaDecoders(rawValue: 1 << 0)
        /// H.264 and HEVC video, re-encoded as VP9, as described above.
        public static let video = SystemMediaDecoders(rawValue: 1 << 1)

        /// The kinds as the renderer switch's value: `audio,video`, and
        /// `direct` for video's direct route, which the environment
        /// variable `CEFSWIFT_DIRECT_VIDEO=0` turns off, for the VP9 route
        /// everywhere (see the design notes' "The direct route, measured").
        var switchValue: String {
            var kinds = [(SystemMediaDecoders.audio, "audio"), (.video, "video")].filter { contains($0.0) }.map(\.1)
            if contains(.video), ProcessInfo.processInfo.environment["CEFSWIFT_DIRECT_VIDEO"] != "0" { kinds.append("direct") }
            return kinds.joined(separator: ",")
        }
    }
}

/// Decodes audio for the renderers of an app with
/// ``CefRuntime/Configuration/Services/SystemMediaDecoders/audio``, through
/// the media service.
///
/// The browser process only relays: a renderer's `cefswift.media.decode`
/// payload carries the page's packets, which go to the service as they
/// are; the service's FLAC segments come back to the frame that asked.
/// Neither the page's audio nor the service's answer is parsed here. Each
/// stream is named by the frame that asked and the renderer's stream
/// number.
@MainActor
final class CefMediaDecoding {
    static let shared = CefMediaDecoding()

    /// The service's bundle in the app: `Contents/XPCServices/*.xpc`
    /// with this bundle identifier suffix.
    nonisolated static let serviceIdentifierSuffix = ".media"

    private var connection: NSXPCConnection?

    /// Whether the option is on and the app carries the service.
    nonisolated static func isAvailable(configuration: CefRuntime.Configuration) -> Bool {
        !configuration.services.systemMediaDecoders.isEmpty && serviceName != nil
    }

    /// The service's name, the bundle identifier of the app's media
    /// service, when the app has one.
    nonisolated static let serviceName: String? = {
        guard let identifier = Bundle.main.bundleIdentifier else { return nil }
        let name = identifier + serviceIdentifierSuffix
        let services = Bundle.main.bundleURL.appendingPathComponent("Contents/XPCServices", isDirectory: true)
        let bundles = (try? FileManager.default.contentsOfDirectory(at: services, includingPropertiesForKeys: nil)) ?? []
        return bundles.contains { Bundle(url: $0)?.bundleIdentifier == name } ? name : nil
    }()

    /// The service, through a proxy that runs `failure` on XPC's queue if
    /// the call cannot reach it or the service exits before replying.
    private func service(onFailure failure: @escaping @Sendable (Error) -> Void = { _ in })
        -> CefMediaServiceInterface?
    {
        if connection == nil, let name = Self.serviceName {
            let connection = NSXPCConnection(serviceName: name)
            connection.remoteObjectInterface = CefMediaServiceInterfaceDescription.make()
            // A service that exits or crashes is started again by the next
            // call; the streams it held start over.
            connection.invalidationHandler = Self.invalidated
            connection.resume()
            self.connection = connection
        }
        return connection?.remoteObjectProxyWithErrorHandler(failure) as? CefMediaServiceInterface
    }

    private nonisolated static let invalidated: @Sendable () -> Void = {
        Task { @MainActor in
            CefMediaDecoding.shared.connection = nil
            CefMediaDecoding.shared.isPrepared = false
        }
    }

    /// A media message from a renderer. Returns whether it was one.
    func received(_ name: String, payload: CefWirePayload, from frame: CefRef<cef_frame_t>) -> Bool {
        guard name.hasPrefix(CefMediaMessage.prefix) else { return false }
        guard let kinds = CefRuntime.shared.configuration?.services.systemMediaDecoders, !kinds.isEmpty else { return true }
        if name == CefMediaMessage.decodeVideo.text, !kinds.contains(.video) { return true }
        if name == CefMediaMessage.prepare.text {
            prepare()
            return true
        }
        let frameID = CefStringUtil.takingUserFree(frame.pointer.pointee.get_identifier(frame.pointer)) ?? ""
        var reader = payload.reader
        guard let header = try? reader.header() else { return true }
        reader.skipHeader()
        let stream = "\(frameID)/\(header.target)"
        switch name {
        case CefMediaMessage.decode.text:
            decode(stream: stream, request: header.call, discontinuity: header.succeeded != 0, reader: reader,
                   payload: payload, frame: frame)
        case CefMediaMessage.decodeVideo.text:
            decodeVideo(stream: stream, request: header.call, discontinuity: header.succeeded != 0, reader: reader,
                        payload: payload, frame: frame)
        case CefMediaMessage.release.text:
            _ = CefMediaFramePorts.shared.takeHeldReplies(stream)
            service()?.releaseStream(stream)
        default:
            break
        }
        return true
    }

    /// Starts the service, and its decoders, ahead of the first decode: a
    /// launch and VideoToolbox's first session are most of the time to a
    /// page's first frame otherwise. Once per connection.
    func prepare() {
        guard !isPrepared, let service = service() else { return }
        isPrepared = true
        service.prepare { }
    }

    private var isPrepared = false

    /// Values: codec, sample rate, channels, configuration (bytes), packets
    /// (bytes), sizes (bytes), timing (bytes). The byte runs stay in the
    /// payload's memory until the service has its copy.
    private func decode(
        stream: String, request: Int32, discontinuity: Bool, reader: CefWireReader, payload: CefWirePayload,
        frame: CefRef<cef_frame_t>
    ) {
        var reader = reader
        guard let codec = try? reader.readString(),
              let rate = try? reader.readNumber(), let channels = try? reader.readNumber(),
              let configuration = try? reader.readBytes(), let packets = try? reader.readBytes(),
              let sizes = try? reader.readBytes(), let timing = try? reader.readBytes(),
              let service = service(onFailure: Self.failureHandler(request, to: frame))
        else {
            Self.reply(request, result: .failure("The request could not be read."), to: frame)
            return
        }
        // The payload outlives these: XPC copies them before the call
        // returns.
        func data(_ run: UnsafeRawBufferPointer) -> Data {
            run.isEmpty ? Data() : Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: run.baseAddress!), count: run.count, deallocator: .none)
        }
        nonisolated(unsafe) let frame = frame
        withExtendedLifetime(payload) {
            service.decodeAudio(
                stream: stream, codec: codec, sampleRate: rate, channels: Int(channels), configuration: data(configuration),
                discontinuity: discontinuity, packets: data(packets), sizes: data(sizes), timing: data(timing),
                reply: Self.replyHandler(request, to: frame))
        }
    }

    /// Values: codec, width, height, configuration (bytes), packets
    /// (bytes), sizes (bytes), timing (bytes), and the renderer's number
    /// when it has a frame port (``CefMediaFramePorts``).
    private func decodeVideo(
        stream: String, request: Int32, discontinuity: Bool, reader: CefWireReader, payload: CefWirePayload,
        frame: CefRef<cef_frame_t>
    ) {
        var reader = reader
        guard let codec = try? reader.readString(),
              let width = try? reader.readNumber(), let height = try? reader.readNumber(),
              let configuration = try? reader.readBytes(), let packets = try? reader.readBytes(),
              let sizes = try? reader.readBytes(), let timing = try? reader.readBytes(),
              let service = service(onFailure: Self.failureHandler(request, to: frame))
        else {
            Self.reply(request, result: .failure("The request could not be read."), to: frame)
            return
        }
        let renderer = (try? reader.readNumber()).flatMap { UInt64(exactly: $0) } ?? 0
        // The renderer has looked up the surfaces of the stream's previous
        // replies by now (its requests wait for their replies), and marked
        // them in use: the service may let them go.
        for _ in 0..<CefMediaFramePorts.shared.takeHeldReplies(stream) { service.releaseFrames(stream) }
        func data(_ run: UnsafeRawBufferPointer) -> Data {
            run.isEmpty ? Data() : Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: run.baseAddress!), count: run.count, deallocator: .none)
        }
        withExtendedLifetime(payload) {
            service.decodeVideo(
                stream: stream, codec: codec, width: Int(width), height: Int(height), configuration: data(configuration),
                discontinuity: discontinuity, packets: data(packets), sizes: data(sizes), timing: data(timing),
                reply: Self.videoReplyHandler(request, stream: stream, renderer: renderer, service: service, to: frame))
        }
    }

    /// The service's frames, on its queue. To a renderer with a frame
    /// port they go as IOSurfaces, and the message holds their times; to
    /// any other, each surface's planes are copied once, into the message,
    /// and the service is told it may reuse them.
    private nonisolated static func videoReplyHandler(
        _ request: Int32, stream: String, renderer: UInt64, service: CefMediaServiceInterface, to frame: CefRef<cef_frame_t>
    ) -> @Sendable ([IOSurface]?, Data?, String?) -> Void {
        nonisolated(unsafe) let frame = frame
        nonisolated(unsafe) let service = service
        return { surfaces, times, error in
            guard let surfaces, let times, let first = surfaces.first else {
                if surfaces != nil { service.releaseFrames(stream) }
                let result: Result = surfaces != nil ? .success([]) : .failure(error ?? "The media service failed.")
                reply(request, result: result, to: frame)
                return
            }
            var header = Data()
            for value in [Double(first.width), Double(first.height)] {
                withUnsafeBytes(of: value.bitPattern.littleEndian) { header.append(contentsOf: $0) }
            }
            header.append(times)
            if renderer > 0, CefMediaFramePorts.shared.send(surfaces, request: request, to: renderer) {
                CefMediaFramePorts.shared.holdReply(stream)
                var buffer = CefWireBuffer()
                buffer.append(header: CefWireHeader(call: request, succeeded: true))
                buffer.append(bytes: header.count) { target in header.copyBytes(to: target.assumingMemoryBound(to: UInt8.self), count: header.count) }
                buffer.append(CefMediaMessage.surfacesMarker)
                send(buffer, to: frame)
                return
            }
            defer { service.releaseFrames(stream) }
            CefMediaFramePorts.shared.countCopied(surfaces.count)
            for surface in surfaces { surface.lock(options: .readOnly, seed: nil) }
            defer { for surface in surfaces { surface.unlock(options: .readOnly, seed: nil) } }
            var buffer = CefWireBuffer()
            buffer.append(header: CefWireHeader(call: request, succeeded: true))
            buffer.append(bytes: header.count) { target in header.copyBytes(to: target.assumingMemoryBound(to: UInt8.self), count: header.count) }
            for surface in surfaces {
                nonisolated(unsafe) let surface = surface
                let width = surface.width, height = surface.height
                let chromaWidth = (width + 1) / 2 * 2, chromaHeight = (height + 1) / 2
                buffer.append(bytes: width * height + chromaWidth * chromaHeight) { target in
                    var at = target
                    for (plane, rowBytes, rows) in [(0, width, height), (1, chromaWidth, chromaHeight)] {
                        let source = surface.baseAddressOfPlane(at: plane)
                        let stride = surface.bytesPerRowOfPlane(at: plane)
                        if stride == rowBytes {
                            at.copyMemory(from: source, byteCount: rowBytes * rows)
                            at += rowBytes * rows
                        } else {
                            for row in 0..<rows {
                                at.copyMemory(from: source + row * stride, byteCount: rowBytes)
                                at += rowBytes
                            }
                        }
                    }
                }
            }
            send(buffer, to: frame)
        }
    }

    /// The service's reply, on its queue: the message is built there and
    /// sent from the UI thread. Not isolated to the main actor, which the
    /// queue is not on.
    private nonisolated static func replyHandler(_ request: Int32, to frame: CefRef<cef_frame_t>)
        -> @Sendable ([Data]?, String?) -> Void
    {
        nonisolated(unsafe) let frame = frame
        return { segments, error in
            let result: Result = segments.map { .success($0) } ?? .failure(error ?? "The media service failed.")
            reply(request, result: result, to: frame)
        }
    }

    /// A call that never reached the service, or whose service exited:
    /// the page's append fails rather than waiting.
    private nonisolated static func failureHandler(_ request: Int32, to frame: CefRef<cef_frame_t>)
        -> @Sendable (Error) -> Void
    {
        nonisolated(unsafe) let frame = frame
        return { error in reply(request, result: .failure("The media service failed: \(error.localizedDescription)"), to: frame) }
    }

    enum Result {
        case success([Data])
        case failure(String)
    }

    /// Header: `call` the request, `succeeded`. Values: the segments to
    /// append (bytes each), or the error message.
    private nonisolated static func reply(_ request: Int32, result: Result, to frame: CefRef<cef_frame_t>) {
        var buffer = CefWireBuffer()
        switch result {
        case .success(let segments):
            buffer.append(header: CefWireHeader(call: request, succeeded: true))
            for segment in segments {
                buffer.append(bytes: segment.count) { target in segment.copyBytes(to: target.assumingMemoryBound(to: UInt8.self), count: segment.count) }
            }
        case .failure(let message):
            buffer.append(header: CefWireHeader(call: request, succeeded: false))
            buffer.append(message)
        }
        send(buffer, to: frame)
    }

    /// Sends a `decoded` reply from the UI thread.
    private nonisolated static func send(_ buffer: borrowing CefWireBuffer, to frame: CefRef<cef_frame_t>) {
        guard let message = buffer.makeMessage(CefMediaMessage.decoded) else { return }
        nonisolated(unsafe) let sent = message
        nonisolated(unsafe) let frame = frame
        // CEF's UI thread is the main thread.
        DispatchQueue.main.async {
            if frame.pointer.pointee.is_valid(frame.pointer) != 0 {
                frame.pointer.pointee.send_process_message(frame.pointer, PID_RENDERER, sent)
            } else {
                cefRelease(sent)
            }
        }
    }
}

/// The media service's interface, matched by its Objective-C name. Keep
/// it the same as `MediaServiceProtocol` in `Sources/CefMediaService`.
@objc(CefMediaServiceProtocol)
protocol CefMediaServiceInterface {
    func decodeAudio(
        stream: String, codec: String, sampleRate: Double, channels: Int, configuration: Data,
        discontinuity: Bool, packets: Data, sizes: Data, timing: Data,
        reply: @escaping ([Data]?, String?) -> Void)
    func decodeVideo(
        stream: String, codec: String, width: Int, height: Int, configuration: Data,
        discontinuity: Bool, packets: Data, sizes: Data, timing: Data,
        reply: @escaping ([IOSurface]?, Data?, String?) -> Void)
    func releaseFrames(_ stream: String)
    func releaseStream(_ stream: String)
    func prepare(reply: @escaping () -> Void)
}

enum CefMediaServiceInterfaceDescription {
    static func make() -> NSXPCInterface {
        let interface = NSXPCInterface(with: CefMediaServiceInterface.self)
        interface.setClasses(
            NSSet(array: [NSArray.self, NSData.self]) as? Set<AnyHashable> ?? [],
            for: #selector(CefMediaServiceInterface.decodeAudio(stream:codec:sampleRate:channels:configuration:discontinuity:packets:sizes:timing:reply:)),
            argumentIndex: 0, ofReply: true)
        interface.setClasses(
            NSSet(array: [NSArray.self, IOSurface.self]) as? Set<AnyHashable> ?? [],
            for: #selector(CefMediaServiceInterface.decodeVideo(stream:codec:width:height:configuration:discontinuity:packets:sizes:timing:reply:)),
            argumentIndex: 0, ofReply: true)
        return interface
    }
}
