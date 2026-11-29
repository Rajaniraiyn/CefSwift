import AVFoundation
import AppKit
@_spi(Testing) import CefKit
import SelfTestKit

/// H.264 and HEVC video through the system media decoders
/// (`services.systemMediaDecoders = [.audio, .video]`). The option is
/// app-wide, so a probe turns it on and plays video made here with
/// AVFoundation, served from `selftest://video/`. Each frame carries its
/// number in a row of black and white blocks, which the page reads back
/// from the decoded picture.
extension SelfTest {
    package static func systemVideoChecks() async {
        // The default: the direct route, and VP9 for elements with controls.
        await runProbe("systemVideo", label: "system video", timeout: .seconds(150))
        // The VP9 route everywhere, as the app's environment can choose.
        await runProbe("systemVideo", label: "system video, VP9 route", environment: ["CEFSWIFT_DIRECT_VIDEO": "0"],
                       timeout: .seconds(150))
    }

    /// The probe, with `.audio` and `.video`.
    package static func systemVideoProbeChecks() async {
        do {
            SystemVideoPages.files = try await SystemVideoMedia.make()
        } catch {
            check("AVFoundation writes the test video", false, detail: "\(error)")
            return
        }
        if ProcessInfo.processInfo.environment["CEFSWIFT_DIRECT_VIDEO"] != "0" {
            await directRouteChecks()
            return
        }
        let page = CefPage(url: URL(string: "selftest://video/index.html")!)
        let view = hostWindowed(page)
        defer {
            page.close(force: true)
            view.removeFromSuperview()
        }
        guard await loaded(page) else {
            check("page loads", false)
            return
        }
        let support = await evaluate(page, "support()")
        check("H.264 and HEVC, alone and with AAC, are supported through MediaSource",
              ["h264", "hevc", "muxed", "hev1"].allSatisfy { support?[$0].boolValue == true },
              detail: support?.text ?? "no result")
        check("canPlayType says probably for H.264 and HEVC, maybe for bare video/mp4",
              support?["canPlay"].stringValue == "probably" && support?["canPlayHEVC"].stringValue == "probably"
                  && support?["canPlayBare"].stringValue == "maybe",
              detail: support?.text ?? "")
        check("a video codec mixed with one Chromium plays stays Chromium's", support?["opus"].boolValue == false,
              detail: support?.text ?? "")
        check("VP9 stays Chromium's own", support?["vp9"].boolValue == true, detail: support?.text ?? "")

        for (name, label) in [("h264.mp4", "H.264"), ("hevc.mp4", "HEVC")] {
            let played = await evaluate(page, "playFile('\(name)')")
            expectPicture(label + " in <video>", played)
            check("\(label) in <video> has its sound", (played?["rms"].doubleValue ?? 0) > 0.05, detail: played?.text ?? "")
            check("\(label) in <video> goes the VP9 route when the direct route is off", played?["direct"].boolValue == false, detail: played?.text ?? "")
            if name == "h264.mp4" {
                check("<video>.src keeps the page's address, and the size is the source's",
                      played?["src"].stringValue == "selftest://video/media/h264.mp4"
                          && played?["width"].intValue == 640 && played?["height"].intValue == 360,
                      detail: played?.text ?? "")
                check("seeking in an H.264 file shows the frame asked for",
                      abs((played?["seekedFrame"].doubleValue ?? -99) - 75) <= 2, detail: played?.text ?? "")
            }
        }
        let controls = await evaluate(page, "playFile('h264.mp4', true)")
        expectPicture("H.264 in <video controls> (VP9 route)", controls)
        check("<video controls> goes the VP9 route", controls?["direct"].boolValue == false, detail: controls?.text ?? "")
        // This page has asked about VP9 (support()), so its MediaSource
        // pages go the VP9 route.
        let separate = await evaluate(page, "playMSE('separate')")
        expectPicture("MediaSource H.264 and AAC in two buffers", separate)
        check("MediaSource video: each append fires one updatestart, update and updateend; buffered is one range",
              separate?["videoEvents"].stringValue?.split(separator: ",").count == 3 * (separate?["videoAppends"].intValue ?? -1)
                  && separate?["ranges"].intValue == 1,
              detail: separate?.text ?? "")
        check("MediaSource video: addSourceBuffer returns a genuine SourceBuffer",
              separate?["proto"].boolValue == true, detail: separate?.text ?? "")
        let muxed = await evaluate(page, "playMSE('muxed')")
        expectPicture("MediaSource H.264 and AAC in one buffer", muxed)
        check("MediaSource H.264 and AAC in one buffer has its sound", (muxed?["rms"].doubleValue ?? 0) > 0.05,
              detail: muxed?.text ?? "")
        let hevc = await evaluate(page, "playMSE('hevc')")
        expectPicture("MediaSource HEVC", hevc)
        expectSurfaces("")
    }

    /// The direct route on a page whose CSP refuses workers: the frames are
    /// written from the page's main thread instead of the shim's worker.
    private static func noWorkerChecks() async {
        let page = CefPage(url: URL(string: "selftest://video/no-workers.html")!)
        let view = hostWindowed(page)
        defer {
            page.close(force: true)
            view.removeFromSuperview()
        }
        guard await loaded(page) else {
            check("page loads (CSP without workers)", false)
            return
        }
        let runs = await evaluate(page, "workerRuns()")
        check("CSP without workers: the page's CSP refuses a blob: worker", runs?.boolValue == false, detail: runs?.text ?? "")
        let played = await evaluate(page, "playFile('h264.mp4')")
        expectPicture("H.264 in <video> (direct route, CSP without workers)", played)
        check("CSP without workers: the picture keeps to the clock (90 % of frames within 35 ms)",
              (played?["clockWithin35"].doubleValue ?? 0) >= 0.9 && (played?["clockFrames"].intValue ?? 0) >= 20,
              detail: played?.text ?? "")
    }

    /// The script's result, or nil, with a failed check naming the step the
    /// page was at, when it has not finished in `timeout`: a step that
    /// stalls fails alone instead of holding up the rest of the probe.
    private static func evaluate(_ page: CefPage, _ script: String, timeout: Duration = .seconds(40)) async -> CefJSON? {
        let result = await Bounded.run(timeout) { try? await page.evaluateJavaScript(script) }
        if case .some(let value) = result { return value }
        let step = await Bounded.run(.seconds(5)) { try? await page.evaluateJavaScript("window.__step || null") }
        check("\(script) finishes within \(timeout)", false, detail: "stalled at: \((step ?? nil)?.text ?? "unknown")")
        return nil
    }

    /// Every decoded frame went to the renderer as an IOSurface on its
    /// frame port, none through the browser process's copy.
    private static func expectSurfaces(_ label: String) {
        let counts = CefRuntime.shared.systemVideoFrameCounts
        check("\(label)decoded frames reach the renderer as IOSurfaces, none copied by the browser process",
              counts.surfaces > 0 && counts.copied == 0, detail: "\(counts.surfaces) as surfaces, \(counts.copied) copied")
    }

    /// The direct route (frames to a MediaStreamTrackGenerator, the
    /// clock element's state on the page's element), on a page that asks
    /// about no codec Chromium plays, so that its MediaSource pages take
    /// it too.
    private static func directRouteChecks() async {
        let page = CefPage(url: URL(string: "selftest://video/index.html")!)
        let view = hostWindowed(page)
        defer {
            page.close(force: true)
            view.removeFromSuperview()
        }
        guard await loaded(page) else {
            check("page loads (direct route)", false)
            return
        }
        for (name, label) in [("h264.mp4", "H.264"), ("hevc.mp4", "HEVC")] {
            let played = await evaluate(page, "playFile('\(name)')")
            expectPicture(label + " in <video> (direct route)", played)
            check("\(label) in <video> (direct route) has its sound, through Web Audio", (played?["rms"].doubleValue ?? 0) > 0.05,
                  detail: played?.text ?? "")
            check("\(label) in <video> goes the direct route", played?["direct"].boolValue == true, detail: played?.text ?? "")
        }
        let controls = await evaluate(page, "playFile('h264.mp4', true)")
        check("<video controls> keeps the VP9 route", controls?["direct"].boolValue == false && (controls?["advanced"].doubleValue ?? 0) > 0.8,
              detail: controls?.text ?? "")
        let separate = await evaluate(page, "playMSE('separate')")
        expectPicture("MediaSource H.264 and AAC in two buffers (direct route)", separate)
        check("MediaSource H.264 (direct route) has its sound", (separate?["rms"].doubleValue ?? 0) > 0.05,
              detail: separate?.text ?? "")
        check("MediaSource H.264 (direct route): one updatestart, update and updateend an append; one range",
              separate?["videoEvents"].stringValue?.split(separator: ",").count == 3 * (separate?["videoAppends"].intValue ?? -1)
                  && separate?["ranges"].intValue == 1, detail: separate?.text ?? "")
        let muxed = await evaluate(page, "playMSE('muxed')")
        expectPicture("MediaSource H.264 and AAC in one buffer (direct route)", muxed)
        let hevc = await evaluate(page, "playMSE('hevc')")
        expectPicture("MediaSource HEVC (direct route)", hevc)
        let element = await evaluate(page, "inspectDirect('h264.mp4')")
        let detail = element?.text ?? "no result"
        check("direct route: srcObject reads null; duration and readyState are the file's",
              element?["srcObject"].boolValue == true && abs((element?["duration"].doubleValue ?? 0) - 4) < 0.1
                  && (element?["readyState"].intValue ?? 0) >= 3, detail: detail)
        check("direct route: play() and pause() drive the clock, which holds while paused",
              element?["pausedBefore"].boolValue == true && element?["pausedPlaying"].boolValue == false
                  && element?["pausedAfter"].boolValue == true && element?["heldWhilePaused"].boolValue == true
                  && (element?["advanced"].doubleValue ?? 0) > 0.4, detail: detail)
        check("direct route: seeking shows the frame asked for",
              abs((element?["seekedFrame"].doubleValue ?? -99) - 90) <= 2, detail: detail)
        let events = element?["events"].stringValue ?? ""
        check("direct route: the media events arrive, in order",
              events.hasPrefix("loadedmetadata,canplay,play,playing")
                  && ["pause", "seeking", "seeked", "timeupdate"].allSatisfy { events.contains($0) }, detail: detail)
        // What tells: the forwarded events are untrusted, and the element's
        // own capture has no audio.
        check("direct route: what a page can tell (untrusted events, a capture without audio)",
              element?["trustedPlay"].boolValue == false && element?["captureKinds"].stringValue == "video", detail: detail)
        expectSurfaces("direct route: ")
        await noWorkerChecks()
    }

    /// What every played video must show: frames, the frame its clock is
    /// at, and the colour drawn.
    private static func expectPicture(_ label: String, _ result: CefJSON?) {
        check("\(label) plays", result?["error"].isNull == true && (result?["advanced"].doubleValue ?? 0) > 0.8,
              detail: result?.text ?? "no result")
        let offsets = result?["offsets"].arrayValue?.compactMap(\.doubleValue) ?? []
        check("\(label) shows the frame its clock is at (within two frames)",
              offsets.count >= 3 && offsets.allSatisfy { abs($0) <= 2 }, detail: result?.text ?? "")
        let colour = (0..<3).map { result?["colour"][$0].doubleValue ?? 0 }
        check("\(label) keeps its colours", zip(colour, [220.0, 40, 40]).allSatisfy { abs($0 - $1) <= 24 },
              detail: result?.text ?? "")
    }
}

/// The test media: 640×360 at 30 frames a second, four seconds, with a
/// 440 Hz tone. Each frame shows its number as ten blocks at the top
/// (white for a one, lowest bit first), a moving bar, and a red patch.
enum SystemVideoMedia {
    package static let width = 640, height = 360, rate = 30, seconds = 4

    package static func make() async throws -> [String: Data] {
        var files: [String: Data] = [:]
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cefswift-selftest-video-\(ProcessInfo.processInfo.processIdentifier)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (name, codec) in [("h264.mp4", AVVideoCodecType.h264), ("hevc.mp4", .hevc)] {
            let url = directory.appendingPathComponent(name)
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            try await write(with: writer, codec: codec, video: true, audio: true)
            files["/media/\(name)"] = try Data(contentsOf: url)
        }
        // Fragmented MP4 as an HLS or DASH player appends it: video and
        // audio apart, both in one, and HEVC.
        let sets: [(String, AVVideoCodecType, Bool, Bool)] = [
            ("video", .h264, true, false), ("audio", .h264, false, true), ("muxed", .h264, true, true), ("hevc", .hevc, true, false),
        ]
        for (prefix, codec, video, audio) in sets {
            let writer = AVAssetWriter(contentType: .mpeg4Movie)
            writer.outputFileTypeProfile = .mpeg4AppleHLS
            writer.preferredOutputSegmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
            writer.initialSegmentStartTime = .zero
            let segments = Segments()
            writer.delegate = segments
            try await write(with: writer, codec: codec, video: video, audio: audio)
            files["/media/\(prefix)-init.mp4"] = segments.initialization
            for (index, data) in segments.media.enumerated() { files["/media/\(prefix)-\(index).m4s"] = data }
            files["/media/\(prefix)-count"] = Data(String(segments.media.count).utf8)
        }
        return files
    }

    private final class Segments: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
        var initialization = Data()
        var media: [Data] = []
        func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData data: Data, segmentType: AVAssetSegmentType,
                         segmentReport: AVAssetSegmentReport?) {
            if segmentType == .initialization { initialization = data } else { media.append(data) }
        }
    }

    /// Writes the frames and the tone, interleaved as the writer asks.
    package static func write(with writer: AVAssetWriter, codec: AVVideoCodecType, video: Bool, audio: Bool) async throws {
        var videoInput: AVAssetWriterInput?
        var adaptor: AVAssetWriterInputPixelBufferAdaptor?
        if video {
            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: 2_000_000, AVVideoMaxKeyFrameIntervalKey: rate,
                AVVideoAllowFrameReorderingKey: true,
            ]
            if codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: compression,
            ])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            ])
            videoInput = input
        }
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
        while (videoInput != nil && frame < frames) || (audioInput != nil && sample < samples) {
            var progressed = false
            if let videoInput, let adaptor, frame < frames, videoInput.isReadyForMoreMediaData {
                guard let buffer = pixelBuffer(frame: frame, pool: adaptor.pixelBufferPool),
                      adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(rate)))
                else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                frame += 1
                progressed = true
                if frame == frames { videoInput.markAsFinished() }
            }
            if let audioInput, sample < samples, audioInput.isReadyForMoreMediaData {
                let count = min(1024, samples - sample)
                guard let buffer = tone(from: sample, count: count), audioInput.append(buffer)
                else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                sample += count
                progressed = true
                if sample == samples { audioInput.markAsFinished() }
            }
            if !progressed { try await Task.sleep(for: .milliseconds(2)) }
        }
        await finishWriting(writer)
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// Frame `frame`: its number in blocks, a moving bar, a red patch.
    static func pixelBuffer(frame: Int, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) }
        guard let buffer = made else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        // BGRA, little-endian: 0xAARRGGBB.
        func fill(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ colour: UInt32) {
            for y in max(0, y0)..<min(height, y1) {
                let row = (base + y * stride).assumingMemoryBound(to: UInt32.self)
                for x in max(0, x0)..<min(width, x1) { row[x] = colour }
            }
        }
        fill(0, 0, width, height, 0xFF20_2020)
        for bit in 0..<10 { fill(bit * 32, 0, bit * 32 + 32, 32, frame & (1 << bit) != 0 ? 0xFFFF_FFFF : 0xFF00_0000) }
        let bar = (frame * 8) % width
        fill(bar, 80, bar + 16, 280, 0xFFFF_FFFF)
        fill(400, 290, 600, 350, 0xFFDC_2828)
        return buffer
    }

    /// `count` samples of a 440 Hz tone in stereo at 48 kHz from `start`.
    package static func tone(from start: Int, count: Int) -> CMSampleBuffer? {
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
            let value = Float(sin(2 * .pi * 440 * Double(start + i) / 48000) * 0.3)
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

/// `selftest://video/`: the probe's page and media.
package struct SystemVideoPages: CefSchemeHandler {
    /// The media, by path. Set before the page loads.
    package nonisolated(unsafe) static var files: [String: Data] = [:]

    package init() {}

    package func response(for request: CefSchemeRequest) async -> CefSchemeResponse {
        guard let path = request.url?.path else { return .notFound() }
        if path == "/index.html" { return CefSchemeResponse(mimeType: "text/html", body: Data(Self.page.utf8)) }
        // The same page under a CSP that refuses workers, the shim's own
        // among them: frames are written from the main thread.
        if path == "/no-workers.html" {
            return CefSchemeResponse(
                headers: ["Content-Security-Policy": "worker-src 'none'"], mimeType: "text/html", body: Data(Self.page.utf8))
        }
        guard let data = Self.files[path] else { return .notFound() }
        return CefSchemeResponse(mimeType: path.hasSuffix(".mp4") ? "video/mp4" : "application/octet-stream", body: data)
    }

    /// `playFile` and `playMSE` play for a while and resolve to what they
    /// saw: frames whose number is read from the picture, set against the
    /// frame the element's clock is at (`offsets`), the red patch's colour,
    /// and the sound's level.
    package static let page = """
        <title>video</title>
        <body style="margin:0">
        <script>
        const wait = (ms) => new Promise(r => setTimeout(r, ms));
        const canvas = document.createElement('canvas'); canvas.width = 640; canvas.height = 360;
        const g = canvas.getContext('2d', { willReadFrequently: true });
        function readFrame(v) {
          g.drawImage(v, 0, 0, 640, 360);
          const d = g.getImageData(0, 0, 640, 360).data;
          let n = 0; for (let b = 0; b < 10; b++) if (d[(16 * 640 + b * 32 + 16) * 4] > 128) n |= 1 << b;
          const at = (320 * 640 + 500) * 4;
          return { n, colour: [d[at], d[at + 1], d[at + 2]] };
        }
        const step = (name) => { window.__step = name; };
        async function watch(v, seconds) {
          step('watch: audio graph');
          const ctx = new AudioContext(); const an = ctx.createAnalyser(); an.fftSize = 4096;
          const src = ctx.createMediaElementSource(v); src.connect(an); an.connect(ctx.destination); await ctx.resume();
          const offsets = [], clock = []; let colour = null, presented = 0;
          const onFrame = (now, meta) => {
            presented++;
            if (presented > 10 && !v.paused) clock.push((meta.mediaTime - v.currentTime) * 1000 - (meta.expectedDisplayTime - performance.now()));
            if (presented % 10 === 5) { const f = readFrame(v); offsets.push(f.n - Math.round(meta.mediaTime * 30)); colour = f.colour; }
            v.requestVideoFrameCallback(onFrame);
          };
          v.requestVideoFrameCallback(onFrame);
          step('watch: play()');
          const start = v.currentTime; await v.play();
          step('watch: playing');
          const buf = new Float32Array(4096); let rms = 0;
          for (let i = 0; i < seconds * 10; i++) {
            await wait(100);
            an.getFloatTimeDomainData(buf); let e = 0; for (const x of buf) e += x * x; rms = Math.max(rms, Math.sqrt(e / buf.length));
          }
          v.pause(); ctx.close();
          const q = v.getVideoPlaybackQuality();
          const near = clock.filter((x) => Math.abs(x) <= 35).length;
          return { error: null, advanced: v.currentTime - start, offsets, colour, rms, presented,
                   clockWithin35: clock.length ? near / clock.length : 0, clockFrames: clock.length,
                   dropped: q.droppedVideoFrames, total: q.totalVideoFrames, width: v.videoWidth, height: v.videoHeight };
        }
        // Whether a blob: worker runs here: not under no-workers.html's CSP.
        async function workerRuns() {
          try {
            const w = new Worker(URL.createObjectURL(new Blob(['postMessage(1)'], { type: 'text/javascript' })));
            return await Promise.race([new Promise(r => { w.onmessage = () => r(true); w.onerror = () => r(false); }), wait(1500).then(() => false)]);
          } catch (e) { return false; }
        }
        async function seekAndRead(v, time) {
          step('seek: to ' + time);
          v.currentTime = time;
          await new Promise(r => v.addEventListener('seeked', r, { once: true }));
          step('seek: waiting for a frame');
          // The sought frame can reach the screen before 'seeked' is
          // dispatched, and a paused element shows no later one: a callback
          // asked for after 'seeked' may never come. The element's picture
          // is the sought frame either way once 'seeked' has fired.
          await Promise.race([new Promise(r => v.requestVideoFrameCallback(r)), wait(1000)]);
          return readFrame(v).n;
        }
        async function playFile(name, controls = false) {
          const v = document.createElement('video'); v.width = 640; v.controls = controls; document.body.append(v);
          step('playFile ' + name + (controls ? ' controls' : '') + ': loading');
          v.src = '/media/' + name;
          await Promise.race([new Promise(r => v.addEventListener('canplay', r, { once: true })), wait(15000)]);
          if (v.error || v.readyState < 3) return { error: v.error ? v.error.code : 'timeout', readyState: v.readyState };
          const seen = await watch(v, 1.5);
          seen.seekedFrame = await seekAndRead(v, 2.5);
          seen.src = v.src;
          seen.direct = v.captureStream().getAudioTracks().length === 0;
          v.remove();
          return seen;
        }
        // The element of the direct route, as a page sees it.
        async function inspectDirect(name) {
          const v = document.createElement('video'); v.width = 640; document.body.append(v);
          const events = []; const trusted = {};
          for (const e of ['loadedmetadata', 'canplay', 'play', 'playing', 'pause', 'seeking', 'seeked', 'timeupdate', 'ended']) {
            v.addEventListener(e, (ev) => { if (!events.includes(e)) events.push(e); trusted[e] = ev.isTrusted; });
          }
          v.src = '/media/' + name;
          await Promise.race([new Promise(r => v.addEventListener('canplay', r, { once: true })), wait(15000)]);
          const out = { srcObject: v.srcObject === null, duration: v.duration, readyState: v.readyState, pausedBefore: v.paused };
          await v.play();
          await wait(800);
          out.advanced = v.currentTime; out.pausedPlaying = v.paused;
          v.pause(); out.pausedAfter = v.paused;
          const at = v.currentTime; await wait(300); out.heldWhilePaused = Math.abs(v.currentTime - at) < 0.01;
          out.buffered = v.buffered.length ? [v.buffered.start(0), v.buffered.end(0)] : [];
          v.currentTime = 3; await new Promise(r => v.addEventListener('seeked', r, { once: true }));
          // As in seekAndRead: the frame may have been shown already.
          await Promise.race([new Promise(r => v.requestVideoFrameCallback(r)), wait(1000)]); await wait(200);
          out.seekedFrame = readFrame(v).n; out.currentTime = v.currentTime;
          const tracks = v.captureStream().getTracks().map(t => t.kind);
          out.captureKinds = tracks.join(',');
          out.events = events.join(','); out.trustedPlay = trusted.play;
          out.width = v.videoWidth;
          v.remove();
          return out;
        }
        async function appendAll(sb, parts, events) {
          for (const p of parts) await new Promise((res, rej) => {
            sb.addEventListener('updateend', res, { once: true });
            sb.addEventListener('error', () => rej(new Error('append failed')), { once: true });
            sb.appendBuffer(p);
          });
        }
        const get = async (p) => new Uint8Array(await (await fetch('/media/' + p)).arrayBuffer());
        async function segments(prefix) {
          const count = +(await (await fetch(`/media/${prefix}-count`)).text());
          const parts = [await get(`${prefix}-init.mp4`)];
          for (let i = 0; i < count; i++) parts.push(await get(`${prefix}-${i}.m4s`));
          return parts;
        }
        async function playMSE(kind) {
          const v = document.createElement('video'); v.width = 640; document.body.append(v);
          const ms = new MediaSource(); v.src = URL.createObjectURL(ms);
          await new Promise(r => ms.addEventListener('sourceopen', r, { once: true }));
          const types = {
            separate: [['video/mp4; codecs="avc1.64001e"', 'video'], ['audio/mp4; codecs="mp4a.40.2"', 'audio']],
            muxed: [['video/mp4; codecs="avc1.64001e, mp4a.40.2"', 'muxed']],
            hevc: [['video/mp4; codecs="hvc1.1.6.L90.B0"', 'hevc']],
          }[kind];
          const result = {};
          try {
            await Promise.all(types.map(async ([type, prefix], i) => {
              const sb = ms.addSourceBuffer(type);
              const events = []; for (const e of ['updatestart', 'update', 'updateend', 'error']) sb.addEventListener(e, () => events.push(e));
              const parts = await segments(prefix);
              await appendAll(sb, parts);
              if (i === 0) { result.videoEvents = events.join(','); result.videoAppends = parts.length; result.ranges = sb.buffered.length;
                result.proto = Object.getPrototypeOf(sb) === SourceBuffer.prototype && ms.sourceBuffers[0] === sb; }
            }));
          } catch (e) { return { error: String(e) }; }
          ms.endOfStream();
          const seen = await watch(v, 1.5);
          v.remove();
          return { ...seen, ...result };
        }
        function support() {
          const t = (s) => MediaSource.isTypeSupported(s), v = document.createElement('video');
          return {
            h264: t('video/mp4; codecs="avc1.640028"'), hevc: t('video/mp4; codecs="hvc1.1.6.L120.90"'),
            hev1: t('video/mp4; codecs="hev1.1.6.L93.B0"'), muxed: t('video/mp4; codecs="avc1.42E01E,mp4a.40.2"'),
            opus: t('video/mp4; codecs="avc1.42E01E,opus"'), vp9: t('video/mp4; codecs="vp09.00.10.08"'),
            canPlay: v.canPlayType('video/mp4; codecs="avc1.42E01E"'), canPlayHEVC: v.canPlayType('video/mp4; codecs="hvc1.1.6.L93.B0"'),
            canPlayBare: v.canPlayType('video/mp4'),
          };
        }
        </script>
        """
}

/// Waits for an async body for at most a given time, without waiting for
/// the body to notice: a stalled page script cannot be cancelled.
@MainActor
enum Bounded {
    /// The body's result, or nil when the time ran out first.
    package static func run<T: Sendable>(_ timeout: Duration, _ body: @escaping @MainActor () async -> T) async -> T? {
        let once = BoundedOnce<T>()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            Task { @MainActor in once.resume(.some(await body())) }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                once.resume(nil)
            }
        }
    }
}

/// Resumes a continuation once, from whichever finishes first; both run
/// on the main actor.
private final class BoundedOnce<T: Sendable>: @unchecked Sendable {
    var continuation: CheckedContinuation<T?, Never>?
    func resume(_ value: T?) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}

/// Finishes `writer` from a detached task, away from any actor:
/// AVFoundation calls the completion handler on its own queue, and with
/// Swift 6.1 a completion handler made in these modules checks for the main
/// actor there and traps. The writer is not Sendable; nothing else uses it
/// until this returns.
func finishWriting(_ writer: AVAssetWriter, isolation: isolated (any Actor)? = #isolation) async {
    struct Handoff: @unchecked Sendable { let writer: AVAssetWriter }
    let handoff = Handoff(writer: writer)
    await Task.detached { await handoff.writer.finishWriting() }.value
}
