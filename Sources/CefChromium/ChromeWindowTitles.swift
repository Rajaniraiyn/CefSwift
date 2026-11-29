import AppKit
import CefKit
import ObjectiveC

/// How the title of a window Chrome draws follows its active tab's.
///
/// Chromium sets the `NSWindow`'s title on every title change of the
/// active tab. The window's title bar does not show it (Chrome's own tab
/// strip, or the app's views, have the title); it is the window's name in
/// the Window menu, Mission Control and VoiceOver. Each `setTitle:` costs
/// AppKit a new layout of the title bar, the window's drag regions worked
/// out again across every view in it, and a display cycle: for a page that
/// changes its title 20 times a second, a fifth of the browser process's
/// main thread. A title applies at once after a second without a change,
/// and at most once a second while it keeps changing; the last one always
/// applies. Windows held back share one deadline.
@MainActor
enum ChromeWindowTitles {
    private static var isInstalled = false
    /// Windows with a title held back, and that title.
    private static var held: [(window: Weak, title: String)] = []
    private static var isDeadlineSet = false
    nonisolated(unsafe) private static var appliedKey = 0
    private struct Weak { weak var window: NSWindow? }

    private typealias SetTitle = @convention(c) (NSWindow, Selector, NSString) -> Void
    private static var original: SetTitle?
    private static let selector = #selector(setter: NSWindow.title)

    static func install() {
        guard !isInstalled else { return }
        isInstalled = true
        let block: @convention(block) (NSWindow, NSString) -> Void = { window, title in
            let box = UncheckedBox((window, title))
            MainActor.assumeIsolated { ChromeWindowTitles.set(box.value.1 as String, of: box.value.0) }
        }
        _ = CefObjCHook.installFeature(
            "Window titles of Chromium's windows",
            overrides: [
                .init(method: .init("BrowserNativeWidgetWindow", selector, types: "v@:@"), block: block) {
                    original = unsafeBitCast($0, to: SetTitle.self)
                },
            ])
    }

    private static func set(_ title: String, of window: NSWindow) {
        let lastApplied = (objc_getAssociatedObject(window, &appliedKey) as? NSNumber)?.doubleValue ?? 0
        let now = ProcessInfo.processInfo.systemUptime
        if let index = held.firstIndex(where: { $0.window.window === window }) {
            held[index].title = title
            return
        }
        guard now - lastApplied < 1 else {
            apply(title, to: window)
            return
        }
        if title == window.title { return }
        held.append((Weak(window: window), title))
        guard !isDeadlineSet else { return }
        isDeadlineSet = true
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, 1 - (now - lastApplied))) {
            MainActor.assumeIsolated {
                let due = held
                held = []
                isDeadlineSet = false
                for entry in due {
                    if let window = entry.window.window { apply(entry.title, to: window) }
                }
            }
        }
    }

    private static func apply(_ title: String, to window: NSWindow) {
        objc_setAssociatedObject(window, &appliedKey, NSNumber(value: ProcessInfo.processInfo.systemUptime),
                                 .OBJC_ASSOCIATION_RETAIN)
        original?(window, selector, title as NSString)
    }
}
