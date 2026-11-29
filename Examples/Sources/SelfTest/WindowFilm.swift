import AppKit

/// `SELFTEST_FILM=<directory>`: every picture a thread of its own can take
/// of a window, saved there, to look at frame by frame.
final class WindowFilm: @unchecked Sendable {
    private let lock = NSLock()
    private var running = true

    @MainActor
    static func start(_ window: NSWindow, name: String) -> WindowFilm? {
        guard let directory = ProcessInfo.processInfo.environment["SELFTEST_FILM"], window.windowNumber > 0 else { return nil }
        let film = WindowFilm()
        let number = CGWindowID(window.windowNumber)
        Thread.detachNewThread {
            var index = 0
            let start = ProcessInfo.processInfo.systemUptime
            while film.isRunning {
                autoreleasepool {
                    guard let image = ResizeEdgeCapture.picture(of: number) else { return }
                    let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                    let file = String(format: "%@-%05d-%06dms.png", name, index, ms)
                    try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: directory).appending(path: file))
                    index += 1
                }
            }
        }
        return film
    }

    private var isRunning: Bool { lock.withLock { running } }

    func stop() { lock.withLock { running = false } }
}
