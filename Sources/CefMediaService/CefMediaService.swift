import Foundation
import IOSurface

/// The XPC service behind `CefRuntime.Configuration.Services.systemMediaDecoders`:
/// decodes pages' audio with the system's decoders, inside the App Sandbox
/// and outside the app's own process.
///
/// `cef bundle` puts it in `Contents/XPCServices/<App> Media.xpc` and signs
/// it with `com.apple.security.app-sandbox` and nothing else: no network,
/// no files outside its container, no devices. The app's process connects
/// to it; renderers cannot reach it. What it receives is the page's
/// compressed audio, which it parses and decodes here rather than in the
/// app, and what it returns is FLAC in fragmented MP4.
@main
enum CefMediaService {
    static func main() {
        let delegate = ServiceDelegate()
        let listener = NSXPCListener.service()
        listener.delegate = delegate
        listener.resume()
    }
}

/// The interface the app calls, matched by its Objective-C name. Keep it
/// the same as CefKit's `CefMediaServiceInterface`.
@objc(CefMediaServiceProtocol)
protocol MediaServiceProtocol {
    /// Decodes packets of the stream named `stream` and replies with the
    /// segments to append, or an error message. `timing` holds each
    /// packet's start and duration in seconds as pairs of little-endian
    /// doubles; `sizes` each packet's byte length as little-endian
    /// 32-bit integers.
    func decodeAudio(
        stream: String, codec: String, sampleRate: Double, channels: Int, configuration: Data,
        discontinuity: Bool, packets: Data, sizes: Data, timing: Data,
        reply: @escaping ([Data]?, String?) -> Void)

    /// Decodes H.264 or HEVC packets of the stream named `stream` and
    /// replies with the frames, in presentation order, as IOSurfaces of
    /// 4:2:0 video-range `NV12`, and each frame's start, duration and
    /// whether it begins a group of pictures as little-endian doubles;
    /// or an error message. `timing` holds each packet's start, duration
    /// and key flag (0 or 1) as triples of little-endian doubles.
    ///
    /// The service keeps the frames out of the decoder's pool until
    /// ``releaseFrames(_:)``: the caller reads them first.
    func decodeVideo(
        stream: String, codec: String, width: Int, height: Int, configuration: Data,
        discontinuity: Bool, packets: Data, sizes: Data, timing: Data,
        reply: @escaping ([IOSurface]?, Data?, String?) -> Void)

    /// The oldest reply of `stream` not yet released has been read.
    func releaseFrames(_ stream: String)

    /// Forgets the stream.
    func releaseStream(_ stream: String)

    /// Loads the decoders before the first request, and replies.
    func prepare(reply: @escaping () -> Void)
}

final class ServiceDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = MediaService.interface
        connection.exportedObject = MediaService()
        connection.resume()
        return true
    }
}

/// One connection's streams. Calls arrive on the connection's serial
/// queue; audio and video are decoded on a serial queue each, so a page's
/// first video frame does not wait for its first seconds of audio.
final class MediaService: NSObject, MediaServiceProtocol, @unchecked Sendable {
    /// The most streams kept at once; the least recently used goes first.
    static let streamLimit = 32
    /// The largest request, in bytes of packets: a minute of 640 kb/s
    /// E-AC-3 is under 5 MB.
    static let packetLimit = 64 << 20

    static var interface: NSXPCInterface {
        let interface = NSXPCInterface(with: MediaServiceProtocol.self)
        interface.setClasses(
            NSSet(array: [NSArray.self, NSData.self]) as? Set<AnyHashable> ?? [],
            for: #selector(MediaServiceProtocol.decodeAudio(stream:codec:sampleRate:channels:configuration:discontinuity:packets:sizes:timing:reply:)),
            argumentIndex: 0, ofReply: true)
        interface.setClasses(
            NSSet(array: [NSArray.self, IOSurface.self]) as? Set<AnyHashable> ?? [],
            for: #selector(MediaServiceProtocol.decodeVideo(stream:codec:width:height:configuration:discontinuity:packets:sizes:timing:reply:)),
            argumentIndex: 0, ofReply: true)
        return interface
    }

    /// The most replies of a video stream whose frames are held for the
    /// caller at once; older ones go back to the decoder's pool. With 2,
    /// the app's copy of 1080p frames took ten times the CPU, presumably
    /// because the pool handed out surfaces the app was still reading; 4
    /// keeps it at about 1 s of CPU per 16 s of playback.
    static let heldReplyLimit = 4

    /// Audio streams are used on `audioQueue` and video streams (their
    /// `held` frames too) on `videoQueue`; the tables below, under `lock`.
    private let audioQueue = DispatchQueue(label: "cefswift.media.audio")
    private let videoQueue = DispatchQueue(label: "cefswift.media.video")
    private let lock = NSLock()
    private var streams: [String: AudioStream] = [:]
    private var videoStreams: [String: VideoStream] = [:]
    private var lastUse: [String: Int] = [:]
    private var useCounter = 0

    func decodeAudio(
        stream key: String, codec: String, sampleRate: Double, channels: Int, configuration: Data,
        discontinuity: Bool, packets: Data, sizes: Data, timing: Data,
        reply: @escaping ([Data]?, String?) -> Void
    ) {
        nonisolated(unsafe) let reply = reply
        audioQueue.async {
            self.decodeAudioNow(
                stream: key, codec: codec, sampleRate: sampleRate, channels: channels, configuration: configuration,
                discontinuity: discontinuity, packets: packets, sizes: sizes, timing: timing, reply: reply)
        }
    }

    private func decodeAudioNow(
        stream key: String, codec: String, sampleRate: Double, channels: Int, configuration: Data,
        discontinuity: Bool, packets: Data, sizes: Data, timing: Data,
        reply: ([Data]?, String?) -> Void
    ) {
        do {
            let request = try Request(packets: packets, sizes: sizes, timing: timing)
            let stream = try self.stream(key, codec: codec, sampleRate: sampleRate, channels: channels, configuration: configuration)
            let segments = packets.withUnsafeBytes {
                stream.append(packets: $0, sizes: request.sizes, timing: request.timing, discontinuity: discontinuity)
            }
            reply(segments, nil)
        } catch {
            reply(nil, "\(error)")
        }
    }

    func decodeVideo(
        stream key: String, codec: String, width: Int, height: Int, configuration: Data,
        discontinuity: Bool, packets: Data, sizes: Data, timing: Data,
        reply: @escaping ([IOSurface]?, Data?, String?) -> Void
    ) {
        nonisolated(unsafe) let reply = reply
        videoQueue.async {
            self.decodeVideoNow(
                stream: key, codec: codec, width: width, height: height, configuration: configuration,
                discontinuity: discontinuity, packets: packets, sizes: sizes, timing: timing, reply: reply)
        }
    }

    private func decodeVideoNow(
        stream key: String, codec: String, width: Int, height: Int, configuration: Data,
        discontinuity: Bool, packets: Data, sizes: Data, timing: Data,
        reply: ([IOSurface]?, Data?, String?) -> Void
    ) {
        do {
            let request = try Request(packets: packets, sizes: sizes, timing: timing, stride: 3)
            let stream = try videoStream(key, codec: codec, width: width, height: height, configuration: configuration)
            if discontinuity { stream.decoder.reset() }
            let timing = request.values.map {
                SystemVideoDecoder.Timing(start: $0[0], duration: $0[1], isKey: $0[2] != 0)
            }
            let frames = packets.withUnsafeBytes { stream.decoder.decode(packets: $0, sizes: request.sizes, timing: timing) }
            stream.held.append(frames)
            if stream.held.count > Self.heldReplyLimit { stream.held.removeFirst() }
            var times = Data(capacity: frames.count * 24)
            for frame in frames {
                for value in [frame.start, frame.duration, frame.isKey ? 1 : 0] {
                    withUnsafeBytes(of: value.bitPattern.littleEndian) { times.append(contentsOf: $0) }
                }
            }
            reply(frames.map(\.surface), times, nil)
        } catch {
            reply(nil, nil, "\(error)")
        }
    }

    func releaseFrames(_ key: String) {
        videoQueue.async {
            guard let stream = self.locked({ self.videoStreams[key] }), !stream.held.isEmpty else { return }
            stream.held.removeFirst()
        }
    }

    func prepare(reply: @escaping () -> Void) {
        nonisolated(unsafe) let reply = reply
        videoQueue.async {
            SystemVideoDecoder.prepare()
            reply()
        }
    }

    func releaseStream(_ key: String) {
        locked { forget(key) }
    }

    private func forget(_ key: String) {
        streams[key] = nil
        videoStreams[key] = nil
        lastUse[key] = nil
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// A video stream's decoder and the frames it holds for the caller.
    final class VideoStream {
        let decoder: SystemVideoDecoder
        var held: [[SystemVideoDecoder.Frame]] = []
        init(decoder: SystemVideoDecoder) { self.decoder = decoder }
    }

    /// On `videoQueue`.
    private func videoStream(_ key: String, codec: String, width: Int, height: Int, configuration: Data) throws -> VideoStream {
        let existing = locked { () -> VideoStream? in
            useCounter += 1
            lastUse[key] = useCounter
            return videoStreams[key]
        }
        if let existing, existing.decoder.width == width, existing.decoder.height == height {
            return existing
        }
        guard let kind = SystemVideoDecoder.Codec(sampleEntry: codec) else {
            throw SystemAudioDecoder.Failure("unknown codec \(codec)")
        }
        let stream = VideoStream(decoder: try SystemVideoDecoder(
            codec: kind, width: width, height: height, configuration: [UInt8](configuration)))
        locked {
            videoStreams[key] = stream
            evictStreams()
        }
        return stream
    }

    /// Under `lock`.
    private func evictStreams() {
        while streams.count + videoStreams.count > Self.streamLimit,
              let oldest = lastUse.min(by: { $0.value < $1.value })?.key {
            forget(oldest)
        }
    }

    /// On `audioQueue`.
    private func stream(_ key: String, codec: String, sampleRate: Double, channels: Int, configuration: Data) throws -> AudioStream {
        let existing = locked { () -> AudioStream? in
            useCounter += 1
            lastUse[key] = useCounter
            return streams[key]
        }
        if let existing { return existing }
        guard let kind = SystemAudioDecoder.Codec(rawValue: codec) else {
            throw SystemAudioDecoder.Failure("unknown codec \(codec)")
        }
        let decoder = try SystemAudioDecoder(
            codec: kind, sampleRate: sampleRate, channels: channels, configuration: [UInt8](configuration))
        let stream = AudioStream(decoder: decoder)
        locked {
            streams[key] = stream
            evictStreams()
        }
        return stream
    }

    /// A decode request's packet sizes and times, checked against the
    /// packets.
    struct Request {
        var sizes: [Int]
        /// Each packet's `stride` doubles: start, duration, and for video
        /// the key flag.
        var values: [[Double]]

        var timing: [AudioStream.Timing] { values.map { AudioStream.Timing(start: $0[0], duration: $0[1]) } }

        init(packets: Data, sizes sizeBytes: Data, timing timingBytes: Data, stride: Int = 2) throws {
            let count = sizeBytes.count / 4
            guard sizeBytes.count % 4 == 0, timingBytes.count == count * 8 * stride, packets.count <= MediaService.packetLimit
            else { throw SystemAudioDecoder.Failure("malformed request") }
            sizes = sizeBytes.withUnsafeBytes { raw in
                (0..<count).map { Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
            }
            values = timingBytes.withUnsafeBytes { raw in
                (0..<count).map { packet in
                    (0..<stride).map {
                        Double(bitPattern: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: (packet * stride + $0) * 8, as: UInt64.self)))
                    }
                }
            }
            guard sizes.reduce(0, +) <= packets.count, values.allSatisfy({ $0[0].isFinite && $0[1].isFinite && $0[1] >= 0 })
            else { throw SystemAudioDecoder.Failure("malformed request") }
        }
    }
}
