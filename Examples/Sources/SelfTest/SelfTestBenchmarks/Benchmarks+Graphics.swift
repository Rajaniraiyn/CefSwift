import AppKit
@_spi(Testing) import CefKit
import CefSwiftUI
import SelfTestGraphics
import SelfTestKit

extension Benchmarks {
    /// `animation`: each animation on each host, twice (there and back),
    /// with display hitches, frame changes, resizes Chromium is told about,
    /// `resize` events the page sees and refreshes on which an offscreen
    /// page's frame trails the view. `-animationOnly <kind>` runs one host.
    package static func animation() async {
        CefRuntime.shared.energyPolicy = .disabled
        defer { CefRuntime.shared.energyPolicy = .automatic }
        SelfTest.window.orderOut(nil)
        defer { SelfTest.window.orderFront(nil) }
        let only = UserDefaults.standard.string(forKey: "animationOnly")
        let kinds: [AnimationStage.Kind] = [
            .windowed, .offscreen(.live), .offscreenEveryFrameChange, .offscreen(.scaleThenSettle), .webKit,
        ]
        for kind in kinds where only == nil || kind.label == only {
            guard let stage = await AnimationStage(kind) else {
                print("bench error: \(kind.label) did not load")
                continue
            }
            if case .windowed = kind, let native = stage.cefPage?.nativeView {
                print("bench animation windowed layers: \(AnimationStage.layerSummary(native.layer))")
                // Chromium's layers part way through a spring resize.
                stage.start(.springSize)
                for _ in 0..<4 {
                    try? await Task.sleep(for: .milliseconds(60))
                    print("bench animation windowed mid-resize: view \(native.bounds.size), \(AnimationStage.layerGeometry(native.layer))")
                }
                try? await Task.sleep(for: .seconds(1))
                stage.start(.springSize)
                try? await Task.sleep(for: .seconds(1))
            }
            for animation in AnimationStage.Animation.allCases {
                if case .offscreenEveryFrameChange = kind, !animation.changesSize { continue }
                if case .offscreen(.scaleThenSettle) = kind, !animation.changesSize { continue }
                for run in 1...2 {
                    // There, then back: a size grows, then shrinks.
                    for direction in ["there", "back"] {
                        let sample = await stage.measure(animation, seconds: 1.2, returning: false)
                        print("bench animation \(kind.label) \(animation) \(direction) run \(run): \(sample.summary)")
                    }
                }
            }
            stage.close()
            _ = await SelfTest.waitUntil { CefRuntime.shared.pages.isEmpty }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }
}

extension Benchmarks {
    /// `compositor`: presented frames a second, CPU, mouse-to-screen
    /// latency and memory of `CefOffscreenPageView`, for 1280×800,
    /// 2560×1600 and 5120×3200 pixel surfaces (1280×800 and 2560×1600 views
    /// at 1× and 2×; the screen is 2×, so the 1× sizes are views of half
    /// the size).
    package static func compositor() async {
        CefRuntime.shared.energyPolicy = .disabled
        defer { CefRuntime.shared.energyPolicy = .automatic }
        SelfTest.window.orderOut(nil)
        let sizes: [(String, CGSize)] = [
            ("1280x800 @1x", CGSize(width: 640, height: 400)),
            ("1280x800 @2x / 2560x1600 @1x", CGSize(width: 1280, height: 800)),
            ("2560x1600 @2x", CGSize(width: 2560, height: 1600)),
        ]
        let only = UserDefaults.standard.string(forKey: "compositorSize")
        let scene = CompositorStage.Page(rawValue: UserDefaults.standard.string(forKey: "compositorPage") ?? "") ?? .full
        // `-compositorCopy whole` measures copying whole frames.
        CefOffscreenPageView.copiesWholeFrames = UserDefaults.standard.string(forKey: "compositorCopy") == "whole"
        let copy = CefOffscreenPageView.copiesWholeFrames ? "whole" : "damage"
        for (label, points) in sizes where only == nil || label.hasPrefix(only!) {
            for run in 1...2 {
                let memory = MemorySampler()
                memory.start()
                guard let stage = await CompositorStage(points: points, scene: scene) else {
                    print("bench error: \(label) did not load")
                    continue
                }
                try? await Task.sleep(for: .milliseconds(500))
                let cpuStart = ProcessCPU.sample()
                let animated = await stage.animate(for: .seconds(3), resizing: false)
                let used = ProcessCPU.used(from: cpuStart, to: ProcessCPU.sample())
                memory.stop()
                let latencies = scene == .full ? await stage.mouseLatencies(count: 30) : []
                let resized = await stage.animate(for: .seconds(2), resizing: true)
                print(String(
                    format: "bench compositor \(scene.rawValue) copy \(copy) %@ run %d (%.0fx%.0f px): presented %.1f/s, rAF %.1f/s, app CPU %.1f%%, all CPU %.1f%%; mouse to screen median %.1f ms, p90 %.1f ms (%d); peak footprint while animating +%.0f MB; changed on screen %d, torn %d; while resizing changed %d, torn %d of %d",
                    label, run, animated.pixelSize.width, animated.pixelSize.height,
                    animated.presentedPerSecond, animated.rafPerSecond,
                    used.app / animated.seconds * 100, used.total / animated.seconds * 100,
                    latencies.isEmpty ? 0 : latencies[latencies.count / 2],
                    latencies.isEmpty ? 0 : latencies[latencies.count * 9 / 10], latencies.count,
                    memory.peakMB - memory.startMB, animated.mutated, animated.torn,
                    resized.mutated, resized.torn, resized.presented) + "; inconsistent \(animated.inconsistent + resized.inconsistent)")
                stage.close()
                _ = await SelfTest.waitUntil { CefRuntime.shared.pages.isEmpty }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        SelfTest.window.orderFront(nil)
    }
}
