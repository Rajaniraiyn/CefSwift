import Darwin
import Foundation
import IOSurface

/// Hands the media service's decoded video frames to renderers as
/// IOSurfaces, so that the browser process copies no pixels.
///
/// A renderer cannot look a Mach service up once its sandbox is sealed,
/// and CEF's process messages carry bytes, not ports. So the browser
/// process registers a bootstrap name, passed to renderers in a switch.
/// Each renderer, before it seals its sandbox (`CefHelperStartup`), sends
/// it a send right to a port of its own and a random number; only a child
/// process of this one is kept, by its message's audit token. A decode
/// request repeats the number, and the reply's frames go to the port the
/// number names, one Mach message each with the surface's port, ahead of
/// the CEF message with their times: a renderer can have frames sent only
/// to itself. The renderer looks the surfaces up and reads them itself
/// (CefRenderer's `MediaFrames`). A renderer without a port gets the
/// frames copied into the CEF message.
final class CefMediaFramePorts: @unchecked Sendable {
    static let shared = CefMediaFramePorts()

    /// The switch whose value is the bootstrap name, read by
    /// `CefHelperStartup`.
    static let rendererSwitch = "cefswift-media-frames"
    /// A frame message's `msgh_id`: 'cfmf'. The hello's is 'cfmh'.
    static let frameMessageID: mach_msg_id_t = 0x6366_6d66
    static let helloMessageID: mach_msg_id_t = 0x6366_6d68

    /// The bootstrap name, once registered.
    private(set) var name: String?
    private var server = mach_port_t(MACH_PORT_NULL)
    private var source: DispatchSourceMachReceive?
    fileprivate let lock = NSLock()
    /// A renderer's number → its process and a send right to its frame
    /// port.
    private var renderers: [UInt64: (pid: pid_t, port: mach_port_t)] = [:]
    /// Frames sent as IOSurfaces, and frames copied into messages
    /// instead, since launch (SelfTest reads them).
    private(set) var counts = (sent: 0, copied: 0)

    func countCopied(_ frames: Int) {
        lock.lock()
        counts.copied += frames
        lock.unlock()
    }

    /// Registers the bootstrap name the first time, before any renderer
    /// starts, and returns it; nil when it cannot be registered, and
    /// renderers get their frames in CEF messages.
    func start() -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let name { return name }
        let candidate = (Bundle.main.bundleIdentifier ?? "cefswift") + ".media-frames.\(getpid())"
        var port = mach_port_t(MACH_PORT_NULL)
        var bootstrap = mach_port_t(MACH_PORT_NULL)
        guard task_get_special_port(mach_task_self_, TASK_BOOTSTRAP_PORT, &bootstrap) == KERN_SUCCESS,
              bootstrapCheckIn(bootstrap, candidate, &port) == KERN_SUCCESS
        else { return nil }
        server = port
        let source = DispatchSource.makeMachReceiveSource(port: port, queue: DispatchQueue(label: "cefswift.media-frames"))
        source.setEventHandler { [weak self] in self?.receiveHellos() }
        source.resume()
        self.source = source
        name = candidate
        return candidate
    }

    /// Takes each waiting hello: a port descriptor with the renderer's
    /// send right, kept when the sender is a child of this process.
    private func receiveHellos() {
        while true {
            var message = HelloMessage()
            let received = withUnsafeMutablePointer(to: &message) { pointer in
                pointer.withMemoryRebound(to: mach_msg_header_t.self, capacity: 1) { header in
                    mach_msg(header, MACH_RCV_MSG | MACH_RCV_TIMEOUT | Self.auditTrailer, 0,
                             mach_msg_size_t(MemoryLayout<HelloMessage>.size), server, 0, mach_port_name_t(MACH_PORT_NULL))
                }
            }
            guard received == MACH_MSG_SUCCESS else { return }
            let isHello = message.header.msgh_id == Self.helloMessageID
                && message.header.msgh_bits & MACH_MSGH_BITS_COMPLEX != 0 && message.body.msgh_descriptor_count == 1
                && message.port.type == MACH_MSG_PORT_DESCRIPTOR
            let pid = pid_t(bitPattern: message.trailer.msgh_audit.val.5)
            guard isHello, message.port.name != MACH_PORT_NULL, Self.isChild(pid) else {
                mach_msg_destroy(&message.header)
                continue
            }
            let token = UInt64(message.tokenHigh) << 32 | UInt64(message.tokenLow)
            lock.lock()
            // Renderers that exited since, whose rights are dead names.
            for (key, entry) in renderers where entry.pid == pid || kill(entry.pid, 0) != 0 {
                mach_port_deallocate(mach_task_self_, entry.port)
                renderers[key] = nil
            }
            if token != 0 { renderers[token] = (pid, message.port.name) } else { mach_port_deallocate(mach_task_self_, message.port.name) }
            lock.unlock()
        }
    }

    /// Whether `pid` is a process this one started.
    private static func isChild(_ pid: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return pid > 0 && proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && pid_t(info.pbi_ppid) == getpid()
    }

    /// Sends each surface to the renderer whose number is `token` as
    /// frame `index` of `request`, in a message of its own. Returns false,
    /// having sent nothing, when no renderer has the number or it is gone.
    func send(_ surfaces: [IOSurface], request: Int32, to token: UInt64) -> Bool {
        lock.lock()
        let port = renderers[token]?.port
        lock.unlock()
        guard let port else { return false }
        for (index, surface) in surfaces.enumerated() {
            let surfacePort = IOSurfaceCreateMachPort(unsafeBitCast(surface, to: IOSurfaceRef.self))
            var message = FrameMessage()
            message.header.msgh_bits = mach_msg_bits_t(MACH_MSG_TYPE_COPY_SEND) | MACH_MSGH_BITS_COMPLEX
            message.header.msgh_size = mach_msg_size_t(MemoryLayout<FrameMessage>.size)
            message.header.msgh_remote_port = port
            message.header.msgh_id = Self.frameMessageID
            message.body.msgh_descriptor_count = 1
            message.port.name = surfacePort
            message.port.disposition = mach_msg_type_name_t(MACH_MSG_TYPE_MOVE_SEND)
            message.port.type = mach_msg_descriptor_type_t(MACH_MSG_PORT_DESCRIPTOR)
            message.request = request
            message.index = Int32(index)
            message.count = Int32(surfaces.count)
            let sent = withUnsafeMutablePointer(to: &message) { pointer in
                pointer.withMemoryRebound(to: mach_msg_header_t.self, capacity: 1) { header in
                    mach_msg(header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, header.pointee.msgh_size, 0,
                             mach_port_name_t(MACH_PORT_NULL), 50, mach_port_name_t(MACH_PORT_NULL))
                }
            }
            guard sent == MACH_MSG_SUCCESS else {
                // The renderer is gone, or its queue stayed full: what it
                // has of this reply it shows, the rest it goes without.
                mach_port_deallocate(mach_task_self_, surfacePort)
                if sent == MACH_SEND_INVALID_DEST { forget(token, port: port) }
                return index > 0
            }
            lock.lock()
            counts.sent += 1
            lock.unlock()
        }
        return true
    }

    /// Replies whose frames went to a renderer's port and which the
    /// service still holds, by stream.
    private var heldReplies: [String: Int] = [:]

    func holdReply(_ stream: String) {
        lock.lock()
        heldReplies[stream, default: 0] += 1
        lock.unlock()
    }

    /// The stream's held replies, now forgotten: the caller releases them.
    func takeHeldReplies(_ stream: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return heldReplies.removeValue(forKey: stream) ?? 0
    }

    private func forget(_ token: UInt64, port: mach_port_t) {
        lock.lock()
        if renderers[token]?.port == port {
            renderers[token] = nil
            mach_port_deallocate(mach_task_self_, port)
        }
        lock.unlock()
    }

    /// `MACH_RCV_TRAILER_TYPE(MACH_MSG_TRAILER_FORMAT_0) |
    /// MACH_RCV_TRAILER_ELEMENTS(MACH_RCV_TRAILER_AUDIT)`.
    static let auditTrailer: mach_msg_option_t = (0 << 28) | (3 << 24)
}

/// The renderer's hello, as received with its audit trailer.
private struct HelloMessage {
    var header = mach_msg_header_t()
    var body = mach_msg_body_t()
    var port = mach_msg_port_descriptor_t()
    var tokenLow: UInt32 = 0
    var tokenHigh: UInt32 = 0
    var trailer = mach_msg_audit_trailer_t()
}

/// One frame: a surface's port, its request and its place in the reply.
/// Keep the layout the same as CefRenderer's `FrameMessage`.
private struct FrameMessage {
    var header = mach_msg_header_t()
    var body = mach_msg_body_t()
    var port = mach_msg_port_descriptor_t()
    var request: Int32 = 0
    var index: Int32 = 0
    var count: Int32 = 0
}

/// `bootstrap_check_in` from `<servers/bootstrap.h>`, which Swift does not
/// import: registers `name` in the bootstrap namespace and returns its
/// receive right.
@_silgen_name("bootstrap_check_in")
private func bootstrapCheckIn(
    _ bootstrap: mach_port_t, _ name: UnsafePointer<CChar>, _ port: UnsafeMutablePointer<mach_port_t>) -> kern_return_t

extension CefRuntime {
    /// Video frames of the system media decoders sent to renderers as
    /// IOSurfaces, and those copied into process messages instead.
    @_spi(Testing) public nonisolated var systemVideoFrameCounts: (surfaces: Int, copied: Int) {
        let ports = CefMediaFramePorts.shared
        ports.lock.lock()
        defer { ports.lock.unlock() }
        return (ports.counts.sent, ports.counts.copied)
    }
}
