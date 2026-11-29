import Foundation

/// Code inside a framework the app loads that runs as a process of its
/// own: helper apps, XPC services and command-line tools. Sparkle's
/// framework holds four (`Autoupdate`, `Updater.app`, `Installer.xpc`,
/// `Downloader.xpc`). Signing the framework does not sign them, and
/// `codesign --deep` would drop their entitlements, so `cef bundle` signs
/// each one with the app's identity and options first, inside out, keeping
/// the entitlements it has (less ``identityEntitlements``): what
/// notarization and the hardened runtime check.
enum NestedCode {
    struct Item: Equatable {
        var url: URL
        /// A nested framework, signed as a library.
        var isLibrary: Bool
    }

    static let bundleExtensions: Set = ["app", "xpc", "appex"]

    /// The framework's nested code, deepest first: bundles of
    /// ``bundleExtensions``, nested frameworks, and Mach-O executables
    /// outside them. Symbolic links (`Versions/Current`) are not followed,
    /// so each item is listed once.
    static func items(
        in framework: URL,
        readMachO: (URL) -> MachOFile? = { MachOFile(contentsOf: $0) }
    ) throws -> [Item] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: framework, includingPropertiesForKeys: keys)
        else { return [] }
        let binaryName = framework.deletingPathExtension().lastPathComponent
        var bundles: [Item] = []
        var executables: [URL] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true {
                if bundleExtensions.contains(url.pathExtension) {
                    bundles.append(Item(url: url, isLibrary: false))
                } else if url.pathExtension == "framework" {
                    bundles.append(Item(url: url, isLibrary: true))
                }
                continue
            }
            // The framework's own binary is the framework's to sign.
            guard values.isRegularFile == true, url.lastPathComponent != binaryName,
                  let file = readMachO(url), file.slices.first?.installName == nil else { continue }
            executables.append(url)
        }
        // An executable inside a nested bundle is that bundle's.
        let loose = executables.filter { executable in
            !bundles.contains { executable.path.hasPrefix($0.url.path + "/") }
        }
        let items = bundles + loose.map { Item(url: $0, isLibrary: false) }
        return items.sorted { $0.url.pathComponents.count > $1.url.pathComponents.count }
    }

    /// Entitlements that name the identity code was signed with rather than
    /// what it may do. Sparkle's `Autoupdate` carries
    /// `com.apple.application-identifier` from its own ad hoc build; signed
    /// again with a Developer ID and no provisioning profile, it would not
    /// launch.
    static let identityEntitlements: Set = ["com.apple.application-identifier", "com.apple.developer.team-identifier"]

    /// The entitlements `url` is signed with, or none, less
    /// ``identityEntitlements``.
    static func entitlements(of url: URL) -> PlistDictionary {
        guard let result = try? Shell.run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", url.path]),
              result.exitCode == 0, !result.stdout.isEmpty,
              let dictionary = try? Plist.decode(Data(result.stdout.utf8), source: url.path) else { return [:] }
        return keptEntitlements(dictionary)
    }

    static func keptEntitlements(_ entitlements: PlistDictionary) -> PlistDictionary {
        entitlements.filter { !identityEntitlements.contains($0.key) }
    }

    /// Signs the framework's nested code with `signer`, inside out.
    static func sign(in framework: URL, with signer: Signer) throws {
        for item in try items(in: framework) {
            let name = "\(framework.lastPathComponent)-\(item.url.lastPathComponent)"
            if item.isLibrary {
                try signer.sign(item.url, isLibrary: true)
            } else {
                Log.info("Signing \(framework.lastPathComponent)'s \(item.url.lastPathComponent)")
                try signer.sign(item.url, entitlements: entitlements(of: item.url), name: name)
            }
        }
    }
}
