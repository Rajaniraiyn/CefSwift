import CCef
import CefBase

/// The renderer half of the system media decoders
/// (`CefRuntime.Configuration.Services.SystemMediaDecoders`): audio in
/// codecs Chromium lacks, decoded by the system in CefSwift's media
/// service.
///
/// When a document's main world is created, before its scripts, the
/// shim's script (``MediaShimScript``, generated from `MediaShim/*.js`)
/// runs as a function and is handed `native`, an object only it sees, so
/// the page's globals gain nothing:
///
/// - `decode(stream, discontinuity, codec, rate, channels, configuration,
///   packets, sizes, timing)` sends the packets to the browser process,
///   which relays them to the media service, and returns a promise of the
///   FLAC segments to append.
/// - `decodeVideo(stream, discontinuity, codec, width, height,
///   configuration, packets, sizes, timing)` does the same for H.264 or
///   HEVC and returns a promise of the frames: an ArrayBuffer of their
///   size and times, then one of `NV12` per frame. Where the renderer
///   has a frame port (`MediaFrames`), the frames stay in the media
///   service's IOSurfaces and the second ArrayBuffer holds a handle per
///   frame (`Float64`s) instead.
/// - `video` is whether the app turned video on; `direct`, whether its
///   frames go straight to the element (presenter.js).
/// - `copyFrame(handle, buffer)` copies a held frame into the
///   ArrayBuffer as tightly packed `NV12`, lets it go and returns the
///   bytes written (0 when the handle is not held or the buffer is too
///   small); `dropFrame(handle)` lets it go unread.
/// - `prepare()` has the browser process start the media service.
/// - `release(stream)` forgets a stream.
/// - `function(name, implementation)` returns a native function named
///   `name` that calls `implementation` with its `this` and arguments and
///   rethrows what it throws. The script installs these in place of
///   `MediaSource` and `HTMLMediaElement` members, so
///   `Function.prototype.toString` shows `[native code]` for them as for
///   the originals.
@MainActor
final class MediaShim: CefRendererExtension {
    let messagePrefix = CefMediaMessage.prefix

    private struct Pending {
        var context: V8Context
        var promise: V8Value
    }

    private var pending: [Int32: Pending] = [:]
    private var nextRequest: Int32 = 0
    /// What the app turned on: `audio`, `video`.
    private let kinds: Set<String>

    init(kinds: Set<String>) {
        self.kinds = kinds
    }

    func contextCreated(_ context: V8Context, in frame: CefRendererFrame) {
        guard let mainWorld = frame.mainWorldContext, mainWorld.isSame(context) else { return }
        // Web pages and the app's own schemes; not Chromium's own pages.
        let url = frame.url
        let chromiumSchemes = ["chrome:", "chrome-extension:", "chrome-untrusted:", "devtools:", "javascript:"]
        guard !chromiumSchemes.contains(where: url.hasPrefix) else { return }
        guard case .success(let install) = context.run(utf8: MediaShimScript.source), install.isFunction,
              let native = makeNative(for: context)
        else { return }
        install.call(this: nil, [native])
    }

    func contextReleased(_ context: V8Context, in frame: CefRendererFrame) {
        for (request, entry) in pending where entry.context.isSame(context) {
            pending[request] = nil
        }
        if MediaFrames.shared.isAvailable { MediaFrames.shared.drop(in: context) }
    }

    /// The object handed to the script. It keeps its context's wrapper,
    /// which nothing else holds after this callback.
    private func makeNative(for context: V8Context) -> V8Value? {
        V8Value.object { [weak self] name in
            guard let self else { return nil }
            switch name {
            case "decode":
                return V8Value.function("decode") { [weak self] _, arguments in
                    guard let self, arguments.count >= 9 else { return .success(nil) }
                    return .success(self.decode(arguments, in: context))
                }
            case "decodeVideo":
                return V8Value.function("decodeVideo") { [weak self] _, arguments in
                    guard let self, arguments.count >= 9 else { return .success(nil) }
                    return .success(self.decode(arguments, in: context, video: true))
                }
            case "copyFrame":
                return V8Value.function("copyFrame") { _, arguments in
                    guard arguments.count >= 2, let bytes = arguments[1].arrayBufferBytes else { return .success(V8Value.double(0)) }
                    let written = MediaFrames.shared.copy(arguments[0].doubleValue, into: UnsafeMutableRawBufferPointer(mutating: bytes))
                    return .success(V8Value.double(Double(written)))
                }
            case "dropFrame":
                return V8Value.function("dropFrame") { _, arguments in
                    if let handle = arguments.first?.doubleValue { MediaFrames.shared.drop(handle) }
                    return .success(nil)
                }
            case "audio":
                return V8Value.bool(kinds.contains("audio"))
            case "video":
                return V8Value.bool(kinds.contains("video"))
            case "direct":
                return V8Value.bool(kinds.contains("direct"))
            case "prepare":
                return V8Value.function("prepare") { _, _ in
                    // A header alone: a message without a payload is dropped.
                    var buffer = CefWireBuffer()
                    buffer.append(header: CefWireHeader(target: 0))
                    Self.send(buffer, CefMediaMessage.prepare, from: context)
                    return .success(nil)
                }
            case "release":
                return V8Value.function("release") { _, arguments in
                    if let stream = arguments.first {
                        var buffer = CefWireBuffer()
                        buffer.append(header: CefWireHeader(target: stream.intValue))
                        Self.send(buffer, CefMediaMessage.release, from: context)
                    }
                    return .success(nil)
                }
            case "function":
                return V8Value.function("function") { _, arguments in
                    guard arguments.count >= 2, arguments[1].isFunction else { return .success(nil) }
                    return .success(Self.nativeFunction(named: arguments[0].stringValue, calling: arguments[1]))
                }
            default:
                return nil
            }
        }
    }

    /// A native function that calls `implementation`. What the
    /// implementation throws propagates to the caller as thrown, its
    /// type and stack included.
    private static func nativeFunction(named name: String, calling implementation: V8Value) -> V8Value? {
        _ = implementation.raw.pointee.set_rethrow_exceptions(implementation.raw, 1)
        return V8Value.function(name) { this, arguments in
            // On an exception the result is nil and the exception is on
            // its way to the caller; the context is not touched again.
            .success(implementation.callRethrowing(this: this, arguments))
        }
    }

    // MARK: Decoding

    /// Audio: stream, discontinuity, codec, rate, channels, then four
    /// byte runs. Video: the same with width and height for rate and
    /// channels.
    private func decode(_ arguments: [V8Value], in context: V8Context, video: Bool = false) -> V8Value? {
        guard let promise = V8Value.promise() else { return nil }
        nextRequest &+= 1
        let request = nextRequest
        var buffer = CefWireBuffer()
        buffer.append(header: CefWireHeader(target: arguments[0].intValue, call: request, succeeded: arguments[1].boolValue))
        buffer.append(arguments[2].stringValue)
        buffer.append(arguments[3].doubleValue)
        buffer.append(arguments[4].doubleValue)
        // The ArrayBuffers' bytes are copied once, into the message, before
        // this returns to JavaScript.
        for value in arguments[5...8] {
            guard let bytes = value.arrayBufferBytes, !bytes.isEmpty else {
                buffer.appendNull()
                continue
            }
            nonisolated(unsafe) let source = bytes
            buffer.append(bytes: bytes.count) { target in target.copyMemory(from: source.baseAddress!, byteCount: source.count) }
        }
        // Video frames can come as IOSurfaces to this process's frame port.
        if video, MediaFrames.shared.isAvailable { buffer.append(MediaFrames.shared.token) }
        if Self.send(buffer, video ? CefMediaMessage.decodeVideo : CefMediaMessage.decode, from: context) {
            pending[request] = Pending(context: context, promise: promise)
        } else {
            promise.reject("The document is closing.")
        }
        return promise
    }

    @discardableResult
    private static func send(_ buffer: borrowing CefWireBuffer, _ name: CefStaticString, from context: V8Context) -> Bool {
        guard let frame = context.raw.pointee.get_frame(context.raw) else { return false }
        defer { cefRelease(frame) }
        return buffer.send(name, from: frame, to: PID_BROWSER)
    }

    func received(mediaPayload payload: CefWirePayload, in frame: CefRendererFrame) {
        var reader = payload.reader
        guard let header = try? reader.header(),
              let entry = pending.removeValue(forKey: header.call), entry.context.isValid
        else { return }
        reader.skipHeader()
        entry.context.entered {
            guard header.succeeded != 0 else {
                entry.promise.reject((try? reader.readString()) ?? "The system decoder could not decode the audio.")
                return
            }
            // Frames on the frame port: the times, then the marker.
            var probe = reader
            if let times = try? probe.readBytes(), (try? probe.readString()) == CefMediaMessage.surfacesMarker {
                let count = max(0, (times.count / 8 - 2) / 3)
                let handles = MediaFrames.shared.take(request: header.call, count: count, for: entry.context)
                guard let timesValue = V8Value.arrayBuffer(copying: times),
                      let handlesValue = handles.withUnsafeBytes({ V8Value.arrayBuffer(copying: $0) })
                else {
                    for handle in handles { MediaFrames.shared.drop(handle) }
                    entry.promise.reject("The media service sent a malformed reply.")
                    return
                }
                let list = V8Value.array(count: 2)
                list.set(0, timesValue)
                list.set(1, handlesValue)
                entry.promise.resolve(list)
                return
            }
            var segments: [V8Value] = []
            while !reader.isAtEnd {
                // One copy, from the message into the ArrayBuffer.
                guard let bytes = try? reader.readBytes(), let segment = V8Value.arrayBuffer(copying: bytes) else {
                    entry.promise.reject("The media service sent a malformed reply.")
                    return
                }
                segments.append(segment)
            }
            let list = V8Value.array(count: segments.count)
            for (index, segment) in segments.enumerated() { list.set(index, segment) }
            entry.promise.resolve(list)
        }
    }
}
