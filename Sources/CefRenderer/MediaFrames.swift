import CCef
import CefBase
import Darwin
import IOSurface

/// The renderer's side of CefKit's `CefMediaFramePorts`: decoded video
/// frames that arrive as IOSurface ports on this renderer's frame port,
/// held until the media shim reads them.
///
/// Each held surface counts as in use (`IOSurfaceIncrementUseCount`), so
/// the decoder's pool in the media service does not hand it out again
/// until the shim has read it or let it go; the use count ends with the
/// process if it exits first.
@MainActor
final class MediaFrames {
    static let shared = MediaFrames()

    /// The receive right `CefHelperStartup` made before the sandbox was
    /// sealed, if it did, and the number its hello carried, which this
    /// renderer's requests repeat.
    let port: mach_port_t
    let token: Double

    private struct Held {
        var surface: IOSurfaceRef
        var context: V8Context
    }

    private var held: [Double: Held] = [:]
    private var order: [Double] = []
    private var nextHandle = 0.0
    /// Frames that arrived for a request whose CEF message has not.
    private var early: [Int32: [(index: Int32, surface: IOSurfaceRef)]] = [:]
    /// The most frames held at once; past it the oldest are let go: eight
    /// seconds of 30 fps.
    static let limit = 240

    private init() {
        typealias PortFunction = @convention(c) () -> UInt32
        typealias TokenFunction = @convention(c) () -> Double
        // RTLD_DEFAULT: the helper executable links CefHelperStartup.
        let portSymbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "cefswift_helper_media_frame_port")
        let tokenSymbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "cefswift_helper_media_frame_token")
        port = portSymbol.map { unsafeBitCast($0, to: PortFunction.self)() } ?? mach_port_t(MACH_PORT_NULL)
        token = tokenSymbol.map { unsafeBitCast($0, to: TokenFunction.self)() } ?? 0
    }

    var isAvailable: Bool { port != MACH_PORT_NULL && token > 0 }

    /// The `count` frames of `request`, as handles for ``copy(_:into:)``, in
    /// order; a frame that did not arrive within `timeout` milliseconds is
    /// 0. The browser process sends them before the CEF message that
    /// names them, so they are normally waiting.
    func take(request: Int32, count: Int, for context: V8Context, timeout: mach_msg_timeout_t = 20) -> [Double] {
        var surfaces = [IOSurfaceRef?](repeating: nil, count: count)
        var found = 0
        for (index, surface) in early.removeValue(forKey: request) ?? [] where Int(index) < count {
            surfaces[Int(index)] = surface
            found += 1
        }
        while found < count, let message = receive(timeout: timeout) {
            if message.request == request, Int(message.index) < count, surfaces[Int(message.index)] == nil {
                surfaces[Int(message.index)] = message.surface
                found += 1
            } else if message.request > request {
                early[message.request, default: []].append((message.index, message.surface))
            } else {
                IOSurfaceDecrementUseCount(message.surface)
            }
        }
        // Frames of requests before this one will not be asked for.
        for (stale, frames) in early where stale < request {
            for frame in frames { IOSurfaceDecrementUseCount(frame.surface) }
            early[stale] = nil
        }
        let handles = surfaces.map { surface -> Double in
            guard let surface else { return 0 }
            nextHandle += 1
            held[nextHandle] = Held(surface: surface, context: context)
            order.append(nextHandle)
            return nextHandle
        }
        trim()
        return handles
    }


    /// Copies frame `handle` into `target`, an ArrayBuffer's memory, and
    /// lets the frame go. Returns the bytes written: 0 when the handle is
    /// not held or `target` is too small.
    func copy(_ handle: Double, into target: UnsafeMutableRawBufferPointer) -> Int {
        guard let entry = held.removeValue(forKey: handle) else { return 0 }
        defer { letGo(entry.surface) }
        IOSurfaceLock(entry.surface, .readOnly, nil)
        defer { IOSurfaceUnlock(entry.surface, .readOnly, nil) }
        guard let size = Self.packedSize(entry.surface), size <= target.count, let base = target.baseAddress else { return 0 }
        Self.copyPlanes(entry.surface, to: base)
        return size
    }

    /// Lets frame `handle` go unread.
    func drop(_ handle: Double) {
        guard let entry = held.removeValue(forKey: handle) else { return }
        letGo(entry.surface)
    }

    /// A frame read or dropped: its surface may go back to the decoder's
    /// pool. With no frame left held (the video ended, or went away; a
    /// paused one holds its frames), the mapped surfaces go too.
    private func letGo(_ surface: IOSurfaceRef) {
        IOSurfaceDecrementUseCount(surface)
        if held.isEmpty { mapped.removeAll() }
    }

    /// Lets go of every frame of `context`, which is going away.
    func drop(in context: V8Context) {
        for (handle, entry) in held where entry.context.isSame(context) { drop(handle) }
        order.removeAll { held[$0] == nil }
        if held.isEmpty { mapped.removeAll() }
    }

    private func trim() {
        order.removeAll { held[$0] == nil }
        while order.count > Self.limit { drop(order.removeFirst()) }
    }

    /// The decoder's pool hands out the same few surfaces again and again.
    /// Holding each, by its identifier, keeps it mapped in this process,
    /// so that reading it again faults no page in; the least recently
    /// seen go past ``mappedLimit``.
    private var mapped: [IOSurfaceID: (surface: IOSurfaceRef, seen: Int)] = [:]
    private var lookups = 0
    static let mappedLimit = 32

    private func keepMapped(_ surface: IOSurfaceRef) {
        lookups += 1
        mapped[IOSurfaceGetID(surface)] = (surface, lookups)
        guard mapped.count > Self.mappedLimit else { return }
        for (id, _) in mapped.sorted(by: { $0.value.seen < $1.value.seen }).prefix(mapped.count - Self.mappedLimit) {
            mapped[id] = nil
        }
    }

    private struct Received {
        var request: Int32
        var index: Int32
        var surface: IOSurfaceRef
    }

    /// The next frame message, its surface looked up and marked in use.
    /// Messages not from the browser process (the parent) are dropped.
    private func receive(timeout: mach_msg_timeout_t) -> Received? {
        while true {
            var message = FrameMessage()
            let result = withUnsafeMutablePointer(to: &message) { pointer in
                pointer.withMemoryRebound(to: mach_msg_header_t.self, capacity: 1) { header in
                    mach_msg(header, MACH_RCV_MSG | MACH_RCV_TIMEOUT | (3 << 24), 0,
                             mach_msg_size_t(MemoryLayout<FrameMessage>.size), port, timeout, mach_port_name_t(MACH_PORT_NULL))
                }
            }
            guard result == MACH_MSG_SUCCESS else { return nil }
            let fromParent = pid_t(bitPattern: message.trailer.msgh_audit.val.5) == getppid()
            let isFrame = message.header.msgh_id == 0x6366_6d66 && message.header.msgh_bits & MACH_MSGH_BITS_COMPLEX != 0
                && message.body.msgh_descriptor_count == 1 && message.port.type == MACH_MSG_PORT_DESCRIPTOR
            guard fromParent, isFrame, message.port.name != MACH_PORT_NULL else {
                mach_msg_destroy(&message.header)
                continue
            }
            let surface = IOSurfaceLookupFromMachPort(message.port.name)
            mach_port_deallocate(mach_task_self_, message.port.name)
            guard let surface else { continue }
            IOSurfaceIncrementUseCount(surface)
            keepMapped(surface)
            return Received(request: message.request, index: message.index, surface: surface)
        }
    }

    /// The size of the surface's planes without their row padding (`NV12`),
    /// or nil for a surface of another format.
    private static func packedSize(_ surface: IOSurfaceRef) -> Int? {
        guard IOSurfaceGetPlaneCount(surface) == 2 else { return nil }
        let width = IOSurfaceGetWidth(surface), height = IOSurfaceGetHeight(surface)
        return width * height + (width + 1) / 2 * 2 * ((height + 1) / 2)
    }

    /// Writes the locked surface's two planes, without their row padding,
    /// from `start` on: the one copy of the frame's pixels on their way to
    /// the page.
    private static func copyPlanes(_ surface: IOSurfaceRef, to start: UnsafeMutableRawPointer) {
        let width = IOSurfaceGetWidth(surface), height = IOSurfaceGetHeight(surface)
        let chromaWidth = (width + 1) / 2 * 2, chromaHeight = (height + 1) / 2
        var target = start
        for (plane, rowBytes, rows) in [(0, width, height), (1, chromaWidth, chromaHeight)] {
            let source = IOSurfaceGetBaseAddressOfPlane(surface, plane)
            let stride = IOSurfaceGetBytesPerRowOfPlane(surface, plane)
            if stride == rowBytes {
                target.copyMemory(from: source, byteCount: rowBytes * rows)
                target += rowBytes * rows
            } else {
                for row in 0..<rows {
                    target.copyMemory(from: source + row * stride, byteCount: rowBytes)
                    target += rowBytes
                }
            }
        }
    }
}

/// One frame message as received, with its audit trailer. Keep the
/// layout the same as CefKit's `FrameMessage`.
private struct FrameMessage {
    var header = mach_msg_header_t()
    var body = mach_msg_body_t()
    var port = mach_msg_port_descriptor_t()
    var request: Int32 = 0
    var index: Int32 = 0
    var count: Int32 = 0
    var trailer = mach_msg_audit_trailer_t()
}
