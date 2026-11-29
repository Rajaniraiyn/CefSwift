import CCef
import Foundation
import CefBase

/// Owner of the `cef_app_t` and process-level handlers passed to
/// `cef_initialize`. Immutable after `makeApp()`, so safe to call from any
/// CEF thread.
final class CefAppContext: @unchecked Sendable {
    let configuration: CefRuntime.Configuration
    let customSchemes: [CefCustomScheme]
    let pump: CefMessagePump
    /// The client for pages created through Chrome's own UI (+1, held
    /// for the process lifetime).
    let defaultClient: UnsafeMutablePointer<cef_client_t>
    private let stringOverrides: [Int32: String]

    /// The Chromium feature that discards a tab in place
    /// (``CefPage/discard()``). On by default; listing it in
    /// ``CefRuntime/Configuration/disabledFeatures`` turns it off.
    static let webContentsDiscardFeature = "WebContentsDiscard"

    /// How Chromium's GPU process hands its frames to the window: through
    /// the remote Core Animation API rather than a `CALayerHost` of its
    /// own context. Off by default: with it, the frames of every page
    /// Chromium draws itself (windowed views, `CefWindow`,
    /// `CefChromeWindow`) never reach the screen on macOS 27.2, though the
    /// page renders (`Page.captureScreenshot` has it), so the view shows
    /// only its background. Offscreen pages, whose frames CefKit copies,
    /// draw either way. Listing it in
    /// ``CefRuntime/Configuration/enabledFeatures`` turns it back on.
    static let remoteCoreAnimationFeature = "RemoteCoreAnimationAPI"

    /// Where Chromium's GPU process takes the display's refresh from:
    /// `CADisplayLink` on its compositor thread, as Chrome does, rather
    /// than a `CVDisplayLink` thread posting to it. With `CVDisplayLink` a
    /// frame's time was up to 2 ms off the display's refresh now and then
    /// (frame intervals of 14.7 and 18.7 ms at 60 Hz), and pages saw it in
    /// `requestAnimationFrame`. On by default; listing it in
    /// ``CefRuntime/Configuration/disabledFeatures`` turns it off.
    static let displayLinkFeature = "CADisplayLinkInGpu"

    /// Chromium's limit on an audio `SourceBuffer`, in megabytes.
    static let audioBufferLimitSwitch = "mse-audio-buffer-size-limit-mb"

    /// Whether pages get the system media decoders: the option is on and
    /// the app carries the media service.
    var usesSystemMediaDecoders: Bool { CefMediaDecoding.isAvailable(configuration: configuration) }

    private var browserProcessHandler: UnsafeMutablePointer<cef_browser_process_handler_t>?
    private var resourceBundleHandler: UnsafeMutablePointer<cef_resource_bundle_handler_t>?

    init(
        configuration: CefRuntime.Configuration,
        pump: CefMessagePump,
        defaultClient: UnsafeMutablePointer<cef_client_t>
    ) {
        self.configuration = configuration
        self.customSchemes = configuration.customSchemes
        self.pump = pump
        self.defaultClient = defaultClient
        self.stringOverrides = Dictionary(
            uniqueKeysWithValues: configuration.stringOverrides.map { ($0.key.rawValue, $0.value) })
    }

    /// Builds the handler structs. The returned `cef_app_t*` carries one
    /// reference, consumed by `cef_initialize`.
    func makeApp() -> UnsafeMutablePointer<cef_app_t> {
        let process = cefAllocate(cef_browser_process_handler_t.self, owner: self)
        // UI thread. Chromium's task runners exist from here on, so the
        // thread actors start sending their jobs to Chromium.
        process.pointee.on_context_initialized = { _ in
            CefThreadExecutor.all.forEach { $0.start() }
            // The default profile's pages use a context sharing the global
            // one's storage; made once the global one exists, it has
            // initialized before the first page needs it.
            MainActor.assumeIsolated { _ = CefProfile.default.requestContext() }
        }
        process.pointee.on_schedule_message_pump_work = { s, delayMS in
            cefOwner(CefAppContext.self, s)?.pump.scheduleWork(delayMilliseconds: delayMS)
        }
        process.pointee.on_before_child_process_launch = { s, commandLine in
            defer { cefRelease(commandLine) }
            guard let commandLine, let owner = cefOwner(CefAppContext.self, s) else { return }
            // The system media decoders: renderers install the media shim
            // only with this switch, and only when the app has the service.
            if owner.usesSystemMediaDecoders {
                CefCommandLine.borrowing(commandLine) { $0.appendSwitch(CefMediaMessage.rendererSwitch) }
            }
            guard !owner.customSchemes.isEmpty else { return }
            // CEF does not tell subprocesses about app-registered schemes;
            // pass them along so the helper registers the same list.
            CefCommandLine.borrowing(commandLine) {
                $0.appendSwitch(
                    CefSchemeList.switchName,
                    value: CefCustomScheme.serialize(owner.customSchemes))
            }
        }
        process.pointee.on_already_running_app_relaunch = { s, commandLine, currentDirectory in
            defer { cefRelease(commandLine) }
            let arguments = commandLine.map { CefCommandLine.borrowing($0) { Array($0.argv.dropFirst()) } } ?? []
            let path = CefStringUtil.string(from: currentDirectory)
            let directory = path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
            // Handled either way: Chromium's default would open a window of
            // Chrome's design, or show one of CefKit's hidden ones.
            MainActor.assumeIsolated { CefRuntime.shared.handleRelaunch(arguments: arguments, workingDirectory: directory) }
            return 1
        }
        process.pointee.get_default_client = { s in
            cefRetained(cefOwner(CefAppContext.self, s)?.defaultClient)
        }
        // A request context Chromium creates itself, for a window it opens
        // from its own UI, gets a handler that finds its profile once the
        // context is ready, so the profile's request filter applies there.
        process.pointee.get_default_request_context_handler = { _ in
            CefProfileContextHandler(policy: nil).makeHandler()
        }
        browserProcessHandler = process

        if !stringOverrides.isEmpty {
            let bundle = cefAllocate(cef_resource_bundle_handler_t.self, owner: self)
            bundle.pointee.get_localized_string = { s, stringID, output in
                guard let output, let replacement = cefOwner(CefAppContext.self, s)?.stringOverrides[stringID]
                else { return 0 }
                CefStringUtil.set(replacement, into: &output.pointee)
                return 1
            }
            resourceBundleHandler = bundle
        }

        let app = cefAllocate(cef_app_t.self, owner: self)
        app.pointee.get_browser_process_handler = { s in
            cefRetained(cefOwner(CefAppContext.self, s)?.browserProcessHandler)
        }
        app.pointee.get_resource_bundle_handler = { s in
            cefRetained(cefOwner(CefAppContext.self, s)?.resourceBundleHandler)
        }
        app.pointee.on_register_custom_schemes = { s, registrar in
            guard let registrar, let owner = cefOwner(CefAppContext.self, s) else { return }
            CefSchemeList.register(owner.customSchemes.map(\.entry), with: registrar)
        }
        app.pointee.on_before_command_line_processing = { s, processType, commandLine in
            defer { cefRelease(commandLine) }
            guard let commandLine, let owner = cefOwner(CefAppContext.self, s),
                  CefStringUtil.string(from: processType).isEmpty  // browser process only
            else { return }
            CefCommandLine.borrowing(commandLine) { owner.configureCommandLine($0) }
        }
        return app
    }

    private func configureCommandLine(_ commandLine: CefCommandLine) {
        for (name, value) in configuration.extraCommandLineSwitches {
            commandLine.appendSwitch(name, value: value)
        }
        // Component updates, hyperlink auditing, the sign-in prompt.
        for name in configuration.policySwitches where !commandLine.hasSwitch(name) {
            commandLine.appendSwitch(name)
        }
        if configuration.safeStorage.resolved() == .mockKeychain, !commandLine.hasSwitch("use-mock-keychain") {
            commandLine.appendSwitch("use-mock-keychain")
        }
        // The system media decoders play audio as lossless FLAC, about
        // twelve times AAC's bytes, so an audio SourceBuffer holds
        // proportionally more: about 8 minutes of 48 kHz stereo.
        if usesSystemMediaDecoders, !commandLine.hasSwitch(Self.audioBufferLimitSwitch) {
            commandLine.appendSwitch(Self.audioBufferLimitSwitch, value: "96")
        }

        var (enabledFeatures, disabledFeatures) = configuration.chromiumFeatures
        let unpacked = configuration.extensions.compactMap { item -> String? in
            if case .unpacked(let directory) = item.source { return directory.path }
            return nil
        }
        if !unpacked.isEmpty {
            commandLine.appendSwitch("load-extension", value: unpacked.joined(separator: ","))
        }
        // Discarding a tab then keeps its WebContents, and so its CefPage
        // and back/forward list. Without it Chromium replaces the
        // WebContents, which CEF reports as the page closing and a new
        // one opening.
        if !disabledFeatures.contains(Self.webContentsDiscardFeature) {
            enabledFeatures.insert(Self.webContentsDiscardFeature)
        }
        if !enabledFeatures.contains(Self.remoteCoreAnimationFeature) {
            disabledFeatures.insert(Self.remoteCoreAnimationFeature)
        }
        if !disabledFeatures.contains(Self.displayLinkFeature) {
            enabledFeatures.insert(Self.displayLinkFeature)
        }
        commandLine.appendValues(enabledFeatures, toListSwitch: "enable-features")
        commandLine.appendValues(disabledFeatures, toListSwitch: "disable-features")

        configuration.onBeforeCommandLineProcessing?(commandLine)
    }
}
