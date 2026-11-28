import CefKit
import Foundation

/// The sign-ins Chromium's password manager keeps for a profile, for a
/// browser's own list of them: what `chrome://password-manager` shows.
///
/// ```swift
/// for credential in try await profile.passwords.list() {
///     print(credential.site, credential.username)
/// }
/// try await profile.passwords.add(url: URL(string: "https://example.com/login")!, username: "me", password: "…")
/// ```
///
/// Calls go to `chrome.passwordsPrivate` on `chrome://password-manager` in
/// a hidden service host: not available in an incognito profile. Chromium
/// fills and saves passwords in Chrome-style pages; Alloy-style pages
/// (`CefWebView`) do not use the password manager.
///
/// Passwords themselves are not read back. `requestPlaintextPassword` asks
/// the user to authenticate with macOS first, and from a hidden service
/// host that request never answered (120 s, CEF 158.0.6); show
/// `chrome://password-manager` in a Chrome-style window to reveal one.
@MainActor
public struct CefPasswords {
    /// A saved sign-in, without its password.
    public struct Credential: Sendable, Hashable, Identifiable {
        /// Chromium's identifier for it, valid while the app runs.
        public var id: Int
        public var username: String
        /// The site it signs in to, as Chromium shows it (`example.com`).
        public var site: String
        /// The site's address.
        public var url: URL?
        public var creationDate: Date?
        /// Whether it is a passkey rather than a password.
        public var isPasskey: Bool
        /// Where Chromium keeps it: `DEVICE`, `ACCOUNT` or both.
        var storedIn: String

        /// Creates a value of your own, for previews and tests.
        public init(id: Int, username: String, site: String, url: URL? = nil, creationDate: Date? = nil, isPasskey: Bool = false) {
            self.id = id
            self.username = username
            self.site = site
            self.url = url
            self.creationDate = creationDate
            self.isPasskey = isPasskey
            storedIn = "DEVICE"
        }
    }

    let profile: CefProfile

    /// The saved sign-ins.
    public func list() async throws -> [Credential] {
        try await call("""
            s => s.p.getSavedPasswordList().then(list => list.map(c => ({
              id: c.id, username: c.username, storedIn: c.storedIn, isPasskey: !!c.isPasskey,
              creationTime: c.creationTime ?? null,
              site: c.affiliatedDomains?.[0]?.name ?? '', url: c.affiliatedDomains?.[0]?.url ?? null,
            })))
            """, [:], as: [Record].self, isIdempotent: true).map(\.credential)
    }

    /// Saves a password for `url` on this device, and returns once Chromium
    /// lists it.
    public func add(url: URL, username: String, password: String, note: String = "") async throws {
        _ = try await call("""
            (s, a) => s.settled(() => s.p.addPassword({ url: a.url, username: a.username, password: a.password, note: a.note, useAccountStore: false }))
            """, ["url": .string(url.absoluteString), "username": .string(username), "password": .string(password), "note": .string(note)],
            as: Bool.self, isIdempotent: false)
    }

    /// Deletes `credential`, and returns once Chromium no longer lists it.
    public func remove(_ credential: Credential) async throws {
        _ = try await call(
            "(s, a) => s.settled(() => s.p.removeCredential(a.id, a.storedIn))",
            ["id": .number(Double(credential.id)), "storedIn": .string(credential.storedIn)], as: Bool.self, isIdempotent: false)
    }

    /// Changes to the saved sign-ins: one value per change, the newest
    /// kept, while the password-manager host runs (a call starts it).
    public var changes: AsyncStream<Void> {
        let events = profile.serviceHosts.events(ChromiumSettingsServices.passwords, "changed", bufferingPolicy: .bufferingNewest(1))
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { for await _ in events { continuation.yield() }; continuation.finish() }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct Record: Decodable {
        var id: Int
        var username: String
        var storedIn: String
        var isPasskey: Bool
        var creationTime: Double?
        var site: String
        var url: String?

        var credential: Credential {
            var made = Credential(
                id: id, username: username, site: site, url: url.flatMap(URL.init(string:)),
                creationDate: creationTime.map { Date(timeIntervalSince1970: $0 / 1000) }, isPasskey: isPasskey)
            made.storedIn = storedIn
            return made
        }
    }

    private func call<Result: Decodable & Sendable>(
        _ function: String, _ arguments: CefJSON, as type: Result.Type, isIdempotent: Bool
    ) async throws -> Result {
        guard !profile.isIncognito else {
            throw CefError.operationFailed("passwords are not available in an incognito profile")
        }
        return try await profile.serviceHosts.call(
            ChromiumSettingsServices.passwords, function, arguments, as: type, isIdempotent: isIdempotent)
    }
}

extension CefProfile {
    /// The sign-ins Chromium's password manager keeps for the profile.
    public var passwords: CefPasswords { CefPasswords(profile: self) }
}
