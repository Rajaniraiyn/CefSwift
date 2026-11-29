import CoreMedia
import Foundation
import IOSurface
import VideoToolbox

/// Decodes one H.264 or HEVC stream with VideoToolbox, in hardware where
/// the Mac has it, into 8-bit 4:2:0 frames (`NV12`, video range) in
/// IOSurfaces, which go to the app's process over XPC without a copy.
///
/// One decoder decodes one stream: frames refer to earlier ones, so
/// packets decoded in a row continue each other, and a stream that jumps
/// (a seek) starts over with ``reset()`` and waits for a key frame.
final class SystemVideoDecoder {
    /// The codecs, by the MP4 sample entry's four-character code.
    enum Codec: String, CaseIterable {
        /// H.264; the configuration is the `avcC` box's body.
        case h264 = "avc1"
        /// HEVC; the configuration is the `hvcC` box's body.
        case hevc = "hvc1"

        init?(sampleEntry: String) {
            switch sampleEntry {
            case "avc1", "avc3": self = .h264
            case "hvc1", "hev1": self = .hevc
            default: return nil
            }
        }

        var codecType: CMVideoCodecType { self == .h264 ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC }
        var atom: String { self == .h264 ? "avcC" : "hvcC" }
    }

    /// One decoded frame, in presentation order once a request is done.
    struct Frame {
        /// The decoder's buffer, which keeps the surface out of its pool
        /// until the frame is released.
        var image: CVPixelBuffer
        var surface: IOSurface
        var start: Double
        var duration: Double
        var isKey: Bool
    }

    /// One packet's times, in seconds, and whether it is a key frame.
    struct Timing: Equatable {
        var start: Double
        var duration: Double
        var isKey: Bool
    }

    /// The largest frame decoded: 8K.
    static let maximumSize = 8192

    let width: Int
    let height: Int
    let isHardware: Bool
    private let format: CMVideoFormatDescription
    private let session: VTDecompressionSession
    /// After a reset, packets wait for a key frame.
    private var needsKeyFrame = true

    init(codec: Codec, width: Int, height: Int, configuration: [UInt8]) throws {
        guard (16...Self.maximumSize).contains(width), (16...Self.maximumSize).contains(height), !configuration.isEmpty else {
            throw SystemAudioDecoder.Failure("unsupported video: \(width)×\(height)")
        }
        self.width = width
        self.height = height
        let atoms: [String: Any] = [codec.atom: Data(configuration)]
        let extensions: [String: Any] = [kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String: atoms]
        var format: CMVideoFormatDescription?
        let formatStatus = CMVideoFormatDescriptionCreate(
            allocator: nil, codecType: codec.codecType, width: Int32(width), height: Int32(height),
            extensions: extensions as CFDictionary, formatDescriptionOut: &format)
        guard formatStatus == noErr, let format else {
            throw SystemAudioDecoder.Failure("the decoder refused the configuration: \(formatStatus)")
        }
        self.format = format
        let specification: [String: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String: true,
        ]
        let destination: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: specification as CFDictionary,
            imageBufferAttributes: destination as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
        guard status == noErr, let session else {
            throw SystemAudioDecoder.Failure("VTDecompressionSessionCreate: \(status)")
        }
        self.session = session
        var hardware: Unmanaged<CFBoolean>?
        VTSessionCopyProperty(session, key: kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                              allocator: nil, valueOut: &hardware)
        isHardware = hardware.map { CFBooleanGetValue($0.takeRetainedValue()) } ?? false
    }

    deinit { VTDecompressionSessionInvalidate(session) }

    /// Opens and closes a hardware H.264 session at a page's first
    /// media: VideoToolbox's first session in a process takes far longer
    /// than later ones (the decoder's service connection and its code are
    /// loaded then), and that time would otherwise be the page's.
    static func prepare() {
        // The parameter sets of a 1920×1080 High profile stream
        // (AVFoundation's).
        let configuration: [UInt8] = [
            0x01, 0x64, 0x00, 0x28, 0xFF, 0xE1, 0x00, 0x0C, 0x27, 0x64, 0x00, 0x28, 0xAC, 0x56, 0x50, 0x1E,
            0x00, 0x89, 0xF9, 0x50, 0x01, 0x00, 0x04, 0x28, 0xEE, 0x3C, 0xB0, 0xFD, 0xF8, 0xF8, 0x00,
        ]
        _ = try? SystemVideoDecoder(codec: .h264, width: 1920, height: 1080, configuration: configuration)
    }

    /// Forgets the previous packets: the next must be a key frame.
    func reset() {
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        needsKeyFrame = true
    }

    /// Decodes `sizes.count` packets in decode order and returns their
    /// frames in presentation order. Packets before the first key frame
    /// after a reset, and packets the decoder refuses, give no frame.
    func decode(packets: UnsafeRawBufferPointer, sizes: [Int], timing: [Timing]) -> [Frame] {
        final class Collected: @unchecked Sendable {
            var frames: [Frame] = []
        }
        let collected = Collected()
        var offset = 0
        for (index, size) in sizes.enumerated() {
            defer { offset += size }
            let time = timing[index]
            if needsKeyFrame {
                guard time.isKey else { continue }
                needsKeyFrame = false
            }
            guard size > 0, offset + size <= packets.count, let sample = sampleBuffer(packets.baseAddress! + offset, size: size, time: time)
            else { continue }
            let isKey = time.isKey
            let duration = time.duration
            VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
                status, _, image, presentation, _ in
                guard status == noErr, let image, let surface = CVPixelBufferGetIOSurface(image)?.takeUnretainedValue() else { return }
                collected.frames.append(Frame(
                    image: image, surface: unsafeBitCast(surface, to: IOSurface.self), start: presentation.seconds,
                    duration: duration, isKey: isKey))
            }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        return collected.frames.sorted { $0.start < $1.start }
    }

    /// The packet as a sample buffer over the request's memory, which
    /// outlives the synchronous decode.
    private func sampleBuffer(_ bytes: UnsafeRawPointer, size: Int, time: Timing) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: UnsafeMutableRawPointer(mutating: bytes), blockLength: size,
            blockAllocator: kCFAllocatorNull, customBlockSource: nil, offsetToData: 0, dataLength: size, flags: 0,
            blockBufferOut: &block) == noErr, let block
        else { return nil }
        var timingInfo = CMSampleTimingInfo(
            duration: CMTime(seconds: time.duration, preferredTimescale: 1_000_000_000),
            presentationTimeStamp: CMTime(seconds: time.start, preferredTimescale: 1_000_000_000), decodeTimeStamp: .invalid)
        var sampleSize = size
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
            sampleTimingArray: &timingInfo, sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sample)
            == noErr
        else { return nil }
        return sample
    }
}
