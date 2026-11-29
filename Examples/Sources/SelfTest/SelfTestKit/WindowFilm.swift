import AppKit
import OwnWindowCapture

/// `SELFTEST_FILM=<directory>`: every frame the screen shows of a window
/// (``OwnWindowCapture/Film``), saved there, to look at frame by frame.
package final class WindowFilm: @unchecked Sendable {
    private let lock = NSLock()
    private var running = true
    private var film: OwnWindowCapture.Film?
    private var index = 0

    private func nextIndex() -> Int {
        lock.withLock {
            defer { index += 1 }
            return index
        }
    }

    @MainActor
    package static func start(_ window: NSWindow, name: String) -> WindowFilm? {
        guard let directory = ProcessInfo.processInfo.environment["SELFTEST_FILM"], window.windowNumber > 0 else { return nil }
        let windowFilm = WindowFilm()
        let number = window.windowNumber
        Task {
            let start = ProcessInfo.processInfo.systemUptime
            let film = try? await OwnWindowCapture.Film.start(windowNumber: number) { image in
                let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                let current = windowFilm.nextIndex()
                let file = String(format: "%@-%05d-%06dms.png", name, current, ms)
                OwnWindowCapture.writePNG(image, to: URL(fileURLWithPath: directory).appending(path: file))
            }
            windowFilm.started(film)
        }
        return windowFilm
    }

    private func started(_ film: OwnWindowCapture.Film?) {
        let keep = lock.withLock { () -> Bool in
            if running { self.film = film }
            return running
        }
        if !keep, let film { Task { await film.stop() } }
    }

    package func stop() {
        let film = lock.withLock { () -> OwnWindowCapture.Film? in
            running = false
            defer { self.film = nil }
            return self.film
        }
        if let film { Task { await film.stop() } }
    }
}
