import AVFoundation
import CefSwiftUI
import SwiftUI

/// `services.systemMediaDecoders = [.audio, .video]` (the gallery turns
/// both on, and its `cefapp.json` lists the `systemMediaDecoders`
/// capability) plays H.264 and HEVC in Chromium pages: macOS decodes them
/// with VideoToolbox in CefSwift's sandboxed media service. An element
/// without native controls shows the decoded frames directly; one with
/// them gets the frames re-encoded as VP9 for Chromium's own player. The
/// demo makes a few seconds of video in each codec with AVFoundation and
/// plays them in plain `<video>` elements and through Media Source
/// Extensions.
struct SystemVideoDemo: Demo {
    let title = "System Video Decoders"
    let summary = "H.264 and HEVC in <video> and MediaSource: decoded by VideoToolbox in a sandboxed service, played as VP9 by Chromium's own element."
    let symbol = "film"
    let category = DemoCategory.page

    func makeView() -> some View { SystemVideoDemoView() }
}

private struct SystemVideoDemoView: View {
    @ViewState private var page: CefPage?

    var body: some View {
        Group {
            if let page {
                CefWebView(page)
            } else {
                ProgressView("Encoding the samples…")
            }
        }
        .task {
            await SystemVideoSamples.prepare()
            page = CefPage(url: SystemVideoSamples.page.url)
        }
        .reportReady {
            while page == nil { try await Task.sleep(for: .milliseconds(50)) }
            try await page?.waitUntilLoaded(timeout: .seconds(30))
        }
        .onDisappear { page?.close(force: true) }
    }
}

@MainActor
private enum SystemVideoSamples {
    static let page = SamplePage("system-video/index.html", title: "System video decoders", body: """
        <h1>System video decoders</h1>
        <p class=muted>Each clip is made by AVFoundation when the demo opens. Chromium's own build plays none of
        them; the media shim hands the video to VideoToolbox in CefSwift's media service, re-encodes the frames as
        VP9 with Chromium's encoder, and plays that through the page's own MediaSource.</p>
        <div class=card id=support></div>
        <div class=card>
          <p><b>H.264 and AAC, no controls</b>: the direct route, VideoToolbox's frames straight to the element; click it to
          play or pause<br><video width=640 src=h264.mp4 onclick="this.paused ? this.play() : this.pause()"></video></p>
          <p><b>H.264 and AAC, native controls</b>: re-encoded as VP9 (<code>avc1.640020</code>, <code>mp4a.40.2</code>)<br><video controls width=640 src=h264.mp4></video></p>
          <p><b>HEVC and AAC</b> (<code>hvc1</code>)<br><video controls width=640 src=hevc.mp4></video></p>
          <p><b>Media Source Extensions</b>, H.264 appended in one-second fragments<br><video controls width=640 id=mse></video></p>
          <p id=quality class=muted></p>
        </div>
        <script>
          const types = ['video/mp4; codecs="avc1.640028"', 'video/mp4; codecs="hvc1.1.6.L120.90"',
            'video/mp4; codecs="avc1.640028,mp4a.40.2"', 'video/mp4; codecs="vp09.00.10.08"'];
          document.getElementById('support').innerHTML = '<b>MediaSource.isTypeSupported</b><br>' +
            types.map((t) => `<code>${t}</code>: ${MediaSource.isTypeSupported(t) ? 'yes' : 'no'}`).join('<br>');
          (async () => {
            const v = document.getElementById('mse'), ms = new MediaSource();
            v.src = URL.createObjectURL(ms);
            await new Promise((r) => ms.addEventListener('sourceopen', r, { once: true }));
            const sb = ms.addSourceBuffer('video/mp4; codecs="avc1.640020"');
            const count = +(await (await fetch('segment-count')).text());
            for (const name of ['segment-init.mp4', ...Array.from({ length: count }, (_, i) => `segment-${i}.m4s`)]) {
              const bytes = await (await fetch(name)).arrayBuffer();
              await new Promise((r) => { sb.addEventListener('updateend', r, { once: true }); sb.appendBuffer(bytes); });
            }
            ms.endOfStream();
          })();
          setInterval(() => {
            const lines = [...document.querySelectorAll('video')].map((v, i) => {
              const q = v.getVideoPlaybackQuality();
              return `Video ${i + 1}: ${v.videoWidth}×${v.videoHeight}, ${q.totalVideoFrames} frames, ${q.droppedVideoFrames} dropped`;
            });
            document.getElementById('quality').textContent = lines.join(' · ');
          }, 500);
        </script>
        """)

    private static var isPrepared = false
    static let width = 1280, height = 720, rate = 30, seconds = 6

    /// Six seconds of an animated test card in each codec, as files and
    /// as fragmented MP4, served beside the page.
    static func prepare() async {
        guard !isPrepared else { return }
        isPrepared = true
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gallery-system-video-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (name, codec) in [("h264.mp4", AVVideoCodecType.h264), ("hevc.mp4", .hevc)] {
            let url = directory.appendingPathComponent(name)
            guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4),
                  (try? await write(with: writer, codec: codec, audio: true)) != nil,
                  let data = try? Data(contentsOf: url)
            else { continue }
            serve("system-video/\(name)", mimeType: "video/mp4", data)
        }
        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
        writer.initialSegmentStartTime = .zero
        let segments = Segments()
        writer.delegate = segments
        if (try? await write(with: writer, codec: .h264, audio: false)) != nil {
            serve("system-video/segment-init.mp4", mimeType: "video/mp4", segments.initialization)
            for (index, data) in segments.media.enumerated() {
                serve("system-video/segment-\(index).m4s", mimeType: "video/mp4", data)
            }
            serve("system-video/segment-count", mimeType: "text/plain", Data(String(segments.media.count).utf8))
        }
    }

    private static func serve(_ path: String, mimeType: String, _ data: Data) {
        SamplePages.store.withLock { $0[path] = (mimeType, data) }
    }

    private final class Segments: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
        var initialization = Data()
        var media: [Data] = []
        func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData data: Data, segmentType: AVAssetSegmentType,
                         segmentReport: AVAssetSegmentReport?) {
            if segmentType == .initialization { initialization = data } else { media.append(data) }
        }
    }

    private static func write(with writer: AVAssetWriter, codec: AVVideoCodecType, audio: Bool) async throws {
        var compression: [String: Any] = [AVVideoAverageBitRateKey: 4_000_000, AVVideoMaxKeyFrameIntervalKey: rate]
        if codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
        ])
        videoInput.expectsMediaDataInRealTime = false
        writer.add(videoInput)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        var audioInput: AVAssetWriterInput?
        if audio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
            ])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audioInput = input
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let frames = rate * seconds, samples = 48000 * seconds
        var frame = 0, sample = 0
        while frame < frames || (audioInput != nil && sample < samples) {
            var progressed = false
            if frame < frames, videoInput.isReadyForMoreMediaData {
                guard let buffer = card(frame: frame, pool: adaptor.pixelBufferPool),
                      adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(rate)))
                else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                frame += 1
                progressed = true
                if frame == frames { videoInput.markAsFinished() }
            }
            if let audioInput, sample < samples, audioInput.isReadyForMoreMediaData {
                let count = min(1024, samples - sample)
                guard let buffer = chime(from: sample, count: count), audioInput.append(buffer)
                else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                sample += count
                progressed = true
                if sample == samples { audioInput.markAsFinished() }
            }
            if !progressed { try await Task.sleep(for: .milliseconds(2)) }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            writer.finishWriting { done.resume() }
        }
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// Colour bars that drift, and a white square that crosses the frame
    /// once a second; the square flashes as the chime sounds.
    private static func card(frame: Int, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) }
        guard let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let bars: [UInt32] = [0xFFC0_C0C0, 0xFFC0_C000, 0xFF00_C0C0, 0xFF00_C000, 0xFFC0_00C0, 0xFFC0_0000, 0xFF00_00C0]
        let shift = frame * 4
        for y in 0..<height {
            let row = (base + y * stride).assumingMemoryBound(to: UInt32.self)
            for x in 0..<width { row[x] = bars[((x + shift) * bars.count / width) % bars.count] }
        }
        let phase = frame % rate
        let size = 120, left = (width - size) * phase / (rate - 1), top = (height - size) / 2
        let colour: UInt32 = phase < 3 ? 0xFFFF_FFFF : 0xFF20_2020
        for y in top..<(top + size) {
            let row = (base + y * stride).assumingMemoryBound(to: UInt32.self)
            for x in left..<(left + size) { row[x] = colour }
        }
        return buffer
    }

    /// A short 880 Hz chime at the start of every second, in stereo.
    private static func chime(from start: Int, count: Int) -> CMSampleBuffer? {
        var description = AudioStreamBasicDescription(
            mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8,
            mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &format)
        guard let format else { return nil }
        var pcm = [Float](repeating: 0, count: count * 2)
        for i in 0..<count {
            let t = Double(start + i) / 48000
            let into = t.truncatingRemainder(dividingBy: 1)
            let value = into < 0.1 ? Float(sin(2 * .pi * 880 * t) * exp(-into * 30) * 0.4) : 0
            pcm[2 * i] = value
            pcm[2 * i + 1] = value
        }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: count * 8, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: count * 8, flags: 0, blockBufferOut: &block)
        guard let block else { return nil }
        pcm.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: count * 8) }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: 48000), packetDescriptions: nil,
            sampleBufferOut: &buffer)
        return buffer
    }
}
