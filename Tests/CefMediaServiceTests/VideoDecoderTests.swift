import CoreMedia
import Foundation
import IOSurface
import Testing
import VideoToolbox

@testable import CefMediaService

@Suite struct VideoDecoderTests {
    /// Compressed video made with the system's encoder: packets in decode
    /// order, their times, and the configuration box an MP4 would carry.
    struct Encoded {
        var packets: [UInt8] = []
        var sizes: [Int] = []
        var timing: [SystemVideoDecoder.Timing] = []
        var configuration: [UInt8] = []
    }

    /// `count` frames of 320×240 whose luma steps by 8 a frame, at 30 a
    /// second, a key frame every `keyInterval`.
    static func encode(codec: SystemVideoDecoder.Codec, count: Int, keyInterval: Int = 10) throws -> Encoded {
        /// The encoder calls back on its own threads.
        final class Sink: @unchecked Sendable {
            private let lock = NSLock()
            private var stored: [CMSampleBuffer] = []
            func append(_ sample: CMSampleBuffer) { lock.withLock { stored.append(sample) } }
            var samples: [CMSampleBuffer] { lock.withLock { stored } }
        }
        let sink = Sink()
        var made: VTCompressionSession?
        try #require(VTCompressionSessionCreate(
            allocator: nil, width: 320, height: 240, codecType: codec.codecType, encoderSpecification: nil,
            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
            compressionSessionOut: &made) == noErr)
        let session = try #require(made)
        defer { VTCompressionSessionInvalidate(session) }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: keyInterval as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanTrue)
        for index in 0..<count {
            var pixels: CVPixelBuffer?
            CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &pixels)
            let buffer = try #require(pixels)
            CVPixelBufferLockBaseAddress(buffer, [])
            for plane in 0..<2 {
                let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!
                let bytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
                memset(base, plane == 0 ? Int32(32 + 8 * index) : 128, bytes)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let time = CMTime(value: CMTimeValue(index), timescale: 30)
            VTCompressionSessionEncodeFrame(
                session, imageBuffer: buffer, presentationTimeStamp: time, duration: CMTime(value: 1, timescale: 30),
                frameProperties: nil, infoFlagsOut: nil
            ) { status, _, sample in
                if status == noErr, let sample { sink.append(sample) }
            }
        }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        var encoded = Encoded()
        for sample in sink.samples {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var bytes = [UInt8](repeating: 0, count: length)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes)
            encoded.packets += bytes
            encoded.sizes.append(length)
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
            encoded.timing.append(SystemVideoDecoder.Timing(
                start: CMSampleBufferGetPresentationTimeStamp(sample).seconds, duration: 1.0 / 30, isKey: !notSync))
            if encoded.configuration.isEmpty, let format = CMSampleBufferGetFormatDescription(sample),
               let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
               let box = atoms[codec.atom] as? Data {
                encoded.configuration = [UInt8](box)
            }
        }
        return encoded
    }

    /// A frame's luma at its centre.
    static func luma(_ frame: SystemVideoDecoder.Frame) -> Int {
        let surface = frame.surface
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let row = surface.baseAddressOfPlane(at: 0) + (surface.height / 2) * surface.bytesPerRowOfPlane(at: 0)
        return Int(row.load(fromByteOffset: surface.width / 2, as: UInt8.self))
    }

    @Test(arguments: [SystemVideoDecoder.Codec.h264, .hevc])
    func decodesEveryFrameInPresentationOrder(codec: SystemVideoDecoder.Codec) throws {
        let encoded = try Self.encode(codec: codec, count: 20)
        try #require(encoded.sizes.count == 20 && !encoded.configuration.isEmpty)
        // B-frames: decode order is not presentation order.
        #expect(encoded.timing.map(\.start) != encoded.timing.map(\.start).sorted())
        let decoder = try SystemVideoDecoder(codec: codec, width: 320, height: 240, configuration: encoded.configuration)
        let frames = encoded.packets.withUnsafeBytes {
            decoder.decode(packets: $0, sizes: encoded.sizes, timing: encoded.timing)
        }
        #expect(frames.count == 20)
        #expect(frames.map(\.start) == frames.map(\.start).sorted())
        #expect(frames.first?.isKey == true)
        #expect(frames.allSatisfy { $0.surface.width == 320 && $0.surface.height == 240 })
        #expect(IOSurfaceGetPixelFormat(frames[0].surface) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        // Each frame's luma is the one written, within the encoder's loss.
        for (index, frame) in frames.enumerated() {
            #expect(abs(Self.luma(frame) - (32 + 8 * index)) <= 4, "frame \(index): \(Self.luma(frame))")
        }
    }

    /// After a reset (a seek) the decoder waits for a key frame: the
    /// packets before it give no frame.
    @Test func waitsForAKeyFrameAfterAReset() throws {
        let encoded = try Self.encode(codec: .h264, count: 20)
        let decoder = try SystemVideoDecoder(codec: .h264, width: 320, height: 240, configuration: encoded.configuration)
        let secondKey = try #require(encoded.timing.indices.dropFirst().first { encoded.timing[$0].isKey })
        let skipped = encoded.sizes[..<1].reduce(0, +)
        decoder.reset()
        let frames = encoded.packets.withUnsafeBytes { raw in
            decoder.decode(
                packets: UnsafeRawBufferPointer(rebasing: raw[skipped...]), sizes: Array(encoded.sizes[1...]),
                timing: Array(encoded.timing[1...]))
        }
        #expect(frames.count == encoded.sizes.count - secondKey)
        #expect(frames.first.map { abs($0.start - encoded.timing[secondKey].start) < 0.001 } == true)
    }

    @Test func refusesAConfigurationItCannotUse() {
        #expect(throws: SystemAudioDecoder.Failure.self) {
            try SystemVideoDecoder(codec: .h264, width: 320, height: 240, configuration: [])
        }
        #expect(throws: SystemAudioDecoder.Failure.self) {
            try SystemVideoDecoder(codec: .h264, width: 9000, height: 240, configuration: [1, 2, 3])
        }
    }

    @Test func readsVideoRequestsOfTriples() throws {
        var timing = Data()
        for value in [0.5, 0.04, 1.0] { withUnsafeBytes(of: value.bitPattern.littleEndian) { timing.append(contentsOf: $0) } }
        var sizes = Data()
        withUnsafeBytes(of: UInt32(3).littleEndian) { sizes.append(contentsOf: $0) }
        let request = try MediaService.Request(packets: Data(count: 3), sizes: sizes, timing: timing, stride: 3)
        #expect(request.sizes == [3] && request.values == [[0.5, 0.04, 1.0]])
        #expect(throws: SystemAudioDecoder.Failure.self) {
            try MediaService.Request(packets: Data(count: 3), sizes: sizes, timing: timing, stride: 2)
        }
    }
}
