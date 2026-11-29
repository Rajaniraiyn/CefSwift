import CefSwiftUI
import Sparkle
import SwiftUI

/// One `CefWebView` and Check for Updates… in the app menu, with Sparkle 2.
///
/// Sparkle reads its feed and the public EdDSA key from the Info.plist
/// (`SUFeedURL`, `SUPublicEDKey`). The updater starts only when the bundle
/// has a key, so a plain `cef bundle` never asks the network;
/// `demo.sh` bundles 1.0 and 1.1 with a key and a local feed.
///
/// `-installUpdateNow YES` checks at launch, downloads the update in the
/// background and installs it and relaunches as soon as it is ready, with
/// no windows: the demo's `--unattended` run.
@main
struct SparkleExampleApp: CefSwiftApp {
    static var runtimeConfiguration: CefRuntime.Configuration { .embedded }

    private let updates = Updates()
    @ViewState private var page = CefPage(url: Self.pageURL)

    var body: some Scene {
        WindowGroup {
            CefWebView(page)
        }
        .defaultSize(width: 640, height: 400)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updates.controller.updater)
            }
        }
    }

    static var pageURL: URL {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let html = "<title>Sparkle</title><h1>Version \(version)</h1><p>App menu › Check for Updates…</p>"
        return URL(string: "data:text/html," + html.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)!
    }
}

/// Sparkle's updater with its standard windows.
@MainActor
final class Updates: NSObject, SPUUpdaterDelegate {
    private(set) var controller: SPUStandardUpdaterController!
    private let installsNow = UserDefaults.standard.bool(forKey: "installUpdateNow")

    override init() {
        super.init()
        let hasKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil
        controller = SPUStandardUpdaterController(
            startingUpdater: hasKey, updaterDelegate: self, userDriverDelegate: nil)
        if hasKey, installsNow {
            // Downloading silently needs automatic checks on, as if the
            // user had said yes when Sparkle asked.
            controller.updater.automaticallyChecksForUpdates = true
            controller.updater.automaticallyDownloadsUpdates = true
            controller.updater.checkForUpdatesInBackground()
        }
    }

    nonisolated func updater(
        _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock: @escaping () -> Void
    ) -> Bool {
        guard installsNow else { return false }
        immediateInstallationBlock()
        return true
    }
}

/// Enabled while Sparkle can check, as in Sparkle's SwiftUI sample.
struct CheckForUpdatesButton: View {
    let updater: SPUUpdater
    @ViewState private var canCheck = false

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!canCheck)
            .onReceive(updater.publisher(for: \.canCheckForUpdates)) { canCheck = $0 }
    }
}
