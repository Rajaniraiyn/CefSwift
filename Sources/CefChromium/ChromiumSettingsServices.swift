import CefKit

/// The hosts and modules behind Chromium's settings: the WebUI message
/// handlers of `chrome://settings` (zoom levels, clearing browsing data,
/// search engines, media devices, protocol handlers, fonts), the
/// `chrome.autofillPrivate` and `chrome.languageSettingsPrivate` it is
/// granted, and `chrome.passwordsPrivate` on `chrome://password-manager`.
///
/// The settings handlers answer `chrome.send(message, [callbackID, …])`
/// by calling the page's `cr.webUIResponse(callbackID, isSuccess, value)`
/// and report changes through `cr.webUIListenerCallback(event, …)`; a
/// service host shows only the host's `strings.m.js`, so the module
/// defines both. Several handlers `CHECK` their arguments (an unknown
/// content-setting type or browsing-data preference ends the browser
/// process), so the Swift side passes only values it built from its own
/// enums or read back from Chromium.
enum ChromiumSettingsServices {
    static let settingsHost = CefServiceHost(
        name: "settings", document: "chrome://settings/strings.m.js", isAvailableInIncognito: false)

    static let passwordManagerHost = CefServiceHost(
        name: "password-manager", document: "chrome://password-manager/strings.m.js", isAvailableInIncognito: false)

    /// `send(message, …args)` resolves with the handler's answer;
    /// `post(message, …args)` sends a message that has none; `next(event,
    /// ms)` resolves with the arguments of the next `event`. The change
    /// events of the services built on it are emitted.
    static let settings = CefServiceHost.Module(
        name: "settings", hosts: [settingsHost],
        setup: """
            async emit => {
              if (typeof chrome.send !== 'function') throw new Error('chrome.send is not available on this page');
              const pending = new Map(), waiters = new Map();
              let counter = 0;
              const emitted = ['search-engines-changed', 'onZoomLevelsChanged', 'updateDevicesMenu', 'setProtocolHandlers',
                               'setIgnoredProtocolHandlers', 'setHandlersEnabled'];
              window.cr = window.cr || {};
              cr.webUIResponse = (id, isSuccess, value) => {
                const call = pending.get(id);
                if (!call) return;
                pending.delete(id);
                isSuccess ? call.resolve(value) : call.reject(new Error(typeof value === 'string' ? value : JSON.stringify(value)));
              };
              cr.webUIListenerCallback = (name, ...args) => {
                const list = waiters.get(name);
                if (list) { waiters.delete(name); list.forEach(resolve => resolve(args)); }
                if (emitted.includes(name)) emit(name, null);
              };
              chrome.autofillPrivate?.onPersonalDataChanged.addListener(() => emit('autofill-changed', null));
              const send = (message, ...args) => new Promise((resolve, reject) => {
                const id = 'cefswift-' + (++counter);
                pending.set(id, { resolve, reject });
                chrome.send(message, [id, ...args]);
              });
              const post = (message, ...args) => chrome.send(message, args);
              const next = (name, ms) => new Promise((resolve, reject) => {
                const timer = setTimeout(() => reject(new Error(name + ' did not arrive')), ms);
                waiters.set(name, [...(waiters.get(name) ?? []), args => { clearTimeout(timer); resolve(args); }]);
              });
              // Runs `body` and resolves once autofill reports an address
              // list `done(list)` accepts, or after two seconds.
              const autofillSettled = (done, body) => new Promise((resolve, reject) => {
                const p = chrome.autofillPrivate;
                const finish = () => { clearTimeout(timer); p.onPersonalDataChanged.removeListener(listener); resolve(true); };
                const listener = list => { if (done(list)) finish(); };
                const timer = setTimeout(finish, 2000);
                p.onPersonalDataChanged.addListener(listener);
                Promise.resolve().then(body).catch(error => {
                  clearTimeout(timer);
                  p.onPersonalDataChanged.removeListener(listener);
                  reject(error);
                });
              });
              return { send, post, next, autofillSettled };
            }
            """)

    /// `chrome.passwordsPrivate`, with its list's changes emitted as
    /// `changed`. `settled(body)` runs `body` and resolves once Chromium
    /// reports the list changed, or after a second.
    static let passwords = CefServiceHost.Module(
        name: "passwords", hosts: [passwordManagerHost],
        setup: """
            async emit => {
              const p = chrome.passwordsPrivate;
              if (!p) throw new Error('chrome.passwordsPrivate is not available on this page');
              p.onSavedPasswordsListChanged.addListener(() => emit('changed', null));
              const settled = body => new Promise((resolve, reject) => {
                const done = () => { clearTimeout(timer); p.onSavedPasswordsListChanged.removeListener(done); resolve(true); };
                const timer = setTimeout(done, 1000);
                p.onSavedPasswordsListChanged.addListener(done);
                Promise.resolve().then(body).catch(error => {
                  clearTimeout(timer);
                  p.onSavedPasswordsListChanged.removeListener(done);
                  reject(error);
                });
              });
              return { p, settled };
            }
            """)
}

extension CefProfile {
    /// Calls `module` in its settings service host. Incognito profiles have
    /// none: `feature` names what is unavailable in the error.
    func settingsCall<Result: Decodable & Sendable>(
        _ module: CefServiceHost.Module, _ function: String, _ arguments: CefJSON = [:], as type: Result.Type,
        isIdempotent: Bool = false, timeout: Duration = .seconds(15), feature: String
    ) async throws -> Result {
        guard !isIncognito else {
            throw CefError.operationFailed("\(feature) not available in an incognito profile")
        }
        return try await serviceHosts.call(
            module, function, arguments, as: type, timeout: timeout, isIdempotent: isIdempotent)
    }

    /// `module`'s `event`, one value per change, the newest kept.
    func settingsChanges(_ module: CefServiceHost.Module, _ event: String) -> AsyncStream<Void> {
        let events = serviceHosts.events(module, event, bufferingPolicy: .bufferingNewest(1))
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { for await _ in events { continuation.yield() }; continuation.finish() }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
