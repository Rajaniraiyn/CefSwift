import AppKit
import CefKit
import Foundation

/// Pages for the behavior checks, at `selftest://edge/…`.
package struct EdgePages: CefSchemeHandler {
    package init() {}

    package func response(for request: CefSchemeRequest) async -> CefSchemeResponse {
        let path = request.url?.path ?? ""
        switch path {
        case "/slow.html":
            try? await Task.sleep(for: .seconds(4))
            return Self.page("<title>slow</title>")
        case "/icon.png":
            return CefSchemeResponse(mimeType: "image/png", body: Self.iconPNG)
        case "/tone.wav":
            return CefSchemeResponse(mimeType: "audio/wav", body: Self.toneWAV)
        case "/favicon.html":
            return Self.page("<title>favicon</title><link rel=icon href=icon.png><p>favicon</p>")
        case "/heavy.html":
            // A tall page whose `__allocate()` dirties 200 MB in its renderer.
            return Self.page("""
                <title>heavy</title><link rel=icon href=icon.png><div style="height: 5000px">heavy</div>
                <script>window.__allocate = () => (window.__heavy = new Float64Array(25e6).fill(1.5)).length;</script>
                """)
        case "/leave.html":
            return Self.page("""
                <title>leave</title><p>leave</p>
                <script>addEventListener('beforeunload', e => { e.preventDefault(); e.returnValue = ''; });</script>
                """)
        case "/leave-frame.html":
            return Self.page("<title>leave-frame</title><iframe src=\"leave.html\"></iframe>")
        case "/plain-xframe.html":
            return Self.page("<title>plain-xframe</title><iframe src=\"selftest://edge-frame/tab.html\"></iframe>")
        default:
            let name = path.dropFirst().split(separator: ".").first.map(String.init) ?? "page"
            return Self.page("<title>\(name)</title><p>\(name)</p>")
        }
    }

    /// A solid red 32 × 32 PNG.
    package static let iconPNG: Data = {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<32 { for y in 0..<32 { bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: x, y: y) } }
        return bitmap.representation(using: .png, properties: [:])!
    }()

    /// One second of a quiet 440 Hz tone: 16-bit mono PCM at 22.05 kHz.
    static let toneWAV: Data = {
        let rate = 22_050
        var samples = Data(capacity: rate * 2)
        for index in 0..<rate {
            let value = Int16(sin(2 * Double.pi * 440 * Double(index) / Double(rate)) * 3000)
            withUnsafeBytes(of: value.littleEndian) { samples.append(contentsOf: $0) }
        }
        var wav = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + samples.count))
        wav.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        wav.append(contentsOf: Array("data".utf8)); append(UInt32(samples.count))
        wav.append(samples)
        return wav
    }()

    private static func page(_ html: String) -> CefSchemeResponse {
        CefSchemeResponse(mimeType: "text/html", body: Data(html.utf8))
    }
}
