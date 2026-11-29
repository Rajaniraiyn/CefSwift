import CefKit
import Foundation

/// The sites a profile lets handle a scheme (`mailto:`, `web+…:`), which
/// sites register with `navigator.registerProtocolHandler`: what
/// `chrome://settings/handlers` lists.
///
/// ```swift
/// let current = try await profile.protocolHandlers.list()
/// for handler in current.handlers where handler.scheme == "mailto" { print(handler.host, handler.isDefault) }
/// ```
///
/// Calls go to the protocol-handlers handler of `chrome://settings` in a
/// hidden service host: not available in an incognito profile.
@MainActor
public struct CefProtocolHandlers {
    /// A site registered to handle a scheme.
    public struct Handler: Sendable, Hashable {
        /// The scheme, without the colon (`mailto`).
        public var scheme: String
        /// The address Chromium opens, with `%s` for the link.
        public var urlTemplate: String
        /// The registering site's host.
        public var host: String
        /// Whether Chromium opens the scheme's links with it.
        public var isDefault: Bool

        /// Creates a value of your own, for previews and tests.
        public init(scheme: String, urlTemplate: String, host: String, isDefault: Bool = false) {
            self.scheme = scheme
            self.urlTemplate = urlTemplate
            self.host = host
            self.isDefault = isDefault
        }
    }

    /// The registered and the ignored handlers.
    public struct State: Sendable, Hashable {
        /// Whether sites may ask to handle schemes.
        public var isEnabled: Bool
        public var handlers: [Handler]
        /// Handlers the user declined; a site asking again is not prompted.
        public var ignored: [Handler]

        /// Creates a value of your own, for previews and tests.
        public init(isEnabled: Bool, handlers: [Handler], ignored: [Handler] = []) {
            self.isEnabled = isEnabled
            self.handlers = handlers
            self.ignored = ignored
        }
    }

    let profile: CefProfile

    /// The registered and the ignored handlers.
    public func list() async throws -> State {
        try await call("""
            async s => {
              const reports = ['setHandlersEnabled', 'setProtocolHandlers', 'setIgnoredProtocolHandlers'].map(e => s.next(e, 5000));
              s.post('observeProtocolHandlers');
              const [[enabled], [protocols], [ignored]] = await Promise.all(reports);
              return { enabled, protocols, ignored };
            }
            """, [:], isIdempotent: true)
    }

    /// Makes `handler` the one Chromium opens its scheme's links with.
    /// Returns the handlers as they are then.
    @discardableResult
    public func setDefault(_ handler: Handler) async throws -> State {
        try await change("setDefault", handler)
    }

    /// Removes `handler`, registered or ignored. Returns the handlers as
    /// they are then.
    @discardableResult
    public func remove(_ handler: Handler) async throws -> State {
        try await change("removeHandler", handler)
    }

    /// Lets sites ask to handle schemes, or stops them. Returns the
    /// handlers as they are then.
    @discardableResult
    public func setEnabled(_ isEnabled: Bool) async throws -> State {
        try await call("""
            async (s, a) => {
              const reports = ['setHandlersEnabled', 'setProtocolHandlers', 'setIgnoredProtocolHandlers'].map(e => s.next(e, 5000));
              s.post('setHandlersEnabled', a.enabled);
              s.post('observeProtocolHandlers');
              const [[enabled], [protocols], [ignored]] = await Promise.all(reports);
              return { enabled, protocols, ignored };
            }
            """, ["enabled": .bool(isEnabled)], isIdempotent: false)
    }

    /// Changes to the handlers: one value per change, the newest kept,
    /// while the settings host runs and after a ``list()`` call.
    public var changes: AsyncStream<Void> {
        profile.settingsChanges(ChromiumSettingsServices.settings, "setProtocolHandlers")
    }

    private func change(_ message: String, _ handler: Handler) async throws -> State {
        try await call("""
            async (s, a) => {
              s.post(a.message, a.scheme, a.url);
              const reports = ['setHandlersEnabled', 'setProtocolHandlers', 'setIgnoredProtocolHandlers'].map(e => s.next(e, 5000));
              s.post('observeProtocolHandlers');
              const [[enabled], [protocols], [ignored]] = await Promise.all(reports);
              return { enabled, protocols, ignored };
            }
            """, ["message": .string(message), "scheme": .string(handler.scheme), "url": .string(handler.urlTemplate)],
            isIdempotent: false)
    }

    private func call(_ function: String, _ arguments: CefJSON, isIdempotent: Bool) async throws -> State {
        let record = try await profile.settingsCall(
            ChromiumSettingsServices.settings, function, arguments, as: Record.self, isIdempotent: isIdempotent,
            feature: "protocol handlers are")
        return record.state
    }

    private struct Record: Decodable {
        /// One scheme's handlers, as the handler reports them.
        struct Scheme: Decodable {
            var `protocol`: String
            var handlers: [Entry]
        }

        struct Entry: Decodable {
            var `protocol`: String?
            var spec: String
            var host: String?
            var is_default: Bool?
        }

        var enabled: Bool
        var protocols: [Scheme]
        var ignored: [Entry]

        var state: State {
            func handler(_ entry: Entry, scheme: String) -> Handler {
                Handler(scheme: entry.protocol ?? scheme, urlTemplate: entry.spec,
                        host: entry.host ?? URL(string: entry.spec)?.host() ?? "", isDefault: entry.is_default ?? false)
            }
            return State(
                isEnabled: enabled,
                handlers: protocols.flatMap { scheme in scheme.handlers.map { handler($0, scheme: scheme.protocol) } },
                ignored: ignored.map { handler($0, scheme: $0.protocol ?? "") })
        }
    }
}

extension CefProfile {
    /// The sites the profile lets handle a scheme.
    public var protocolHandlers: CefProtocolHandlers { CefProtocolHandlers(profile: self) }
}
