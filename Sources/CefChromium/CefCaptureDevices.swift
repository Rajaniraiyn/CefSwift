import CefKit
import Foundation

/// The cameras and microphones Chromium sees, and the ones a profile
/// prefers: what `chrome://settings/content/camera` and `…/microphone`
/// offer in their device menus, for a browser's own device pickers.
///
/// ```swift
/// let cameras = try await profile.captureDevices.list(.camera)
/// for camera in cameras.devices { print(camera.name, camera.id == cameras.preferred?.id) }
/// try await profile.captureDevices.setPreferred(cameras.devices[0], for: .camera)
/// ```
///
/// The preferred device is the one Chromium's permission prompt picks
/// first and a page gets when it does not ask for a device by
/// `deviceId`. Listing devices does not ask macOS for camera or
/// microphone access.
///
/// Calls go to the media-devices handler of `chrome://settings` in a
/// hidden service host: not available in an incognito profile.
@MainActor
public struct CefCaptureDevices {
    /// A kind of capture device.
    public enum Kind: String, Sendable, CaseIterable {
        case camera
        case microphone

        /// The handler's name for it.
        var handlerName: String { self == .camera ? "camera" : "mic" }
    }

    /// A camera or microphone.
    public struct Device: Sendable, Hashable, Identifiable {
        /// Chromium's identifier for it: the identifier a page's
        /// `getUserMedia` constraints use is derived from it.
        public var id: String
        /// Its name, as Chromium shows it (`FaceTime HD Camera`).
        public var name: String

        /// Creates a value of your own, for previews and tests.
        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// The devices of one kind, and the preferred one.
    public struct List: Sendable, Hashable {
        public var devices: [Device]
        /// The profile's preferred device, or the system default when it
        /// has none; nil when there are no devices.
        public var preferred: Device?

        /// Creates a value of your own, for previews and tests.
        public init(devices: [Device], preferred: Device?) {
            self.devices = devices
            self.preferred = preferred
        }
    }

    let profile: CefProfile

    /// The devices of `kind`. Chromium enumerates them when first asked,
    /// so the first call can take a moment longer.
    public func list(_ kind: Kind) async throws -> List {
        let record = try await profile.settingsCall(ChromiumSettingsServices.settings, """
            async (s, a) => {
              // The handler answers at once with what it knows, which is
              // nothing before Chromium has enumerated the devices, and
              // again when the enumeration completes.
              const next = () => s.next('updateDevicesMenu', 3000).then(r => r[0] === a.type ? r : next());
              const first = next();
              s.post('initializeCaptureDevices', a.type);
              let [, devices, preferred] = await first;
              if (devices.length === 0) {
                const later = await Promise.race([next().catch(() => null), new Promise(r => setTimeout(() => r(null), 1000))]);
                if (later) [, devices, preferred] = later;
              }
              return { devices, preferred };
            }
            """, ["type": .string(kind.handlerName)], as: Record.self, isIdempotent: true, feature: "capture devices are")
        let devices = record.devices.map { Device(id: $0.id, name: Self.trimmedName($0.name)) }
        return List(devices: devices, preferred: devices.first { $0.id == record.preferred })
    }

    /// Makes `device` the profile's preferred device of `kind`.
    public func setPreferred(_ device: Device, for kind: Kind) async throws {
        _ = try await profile.settingsCall(ChromiumSettingsServices.settings, """
            (s, a) => { s.post('setPreferredCaptureDevice', a.type, a.id); return true; }
            """, ["type": .string(kind.handlerName), "id": .string(device.id)], as: Bool.self,
            feature: "capture devices are")
    }

    /// Changes to the device lists or the preferred devices, such as a
    /// camera plugged in: one value per change, the newest kept, while
    /// the settings host runs and after a ``list(_:)`` call.
    public var changes: AsyncStream<Void> {
        profile.settingsChanges(ChromiumSettingsServices.settings, "updateDevicesMenu")
    }

    /// Chromium appends " (System default)" to the system's default
    /// device for its menu.
    static func trimmedName(_ name: String) -> String {
        let suffix = " (System default)"
        return name.hasSuffix(suffix) ? String(name.dropLast(suffix.count)) : name
    }

    private struct Record: Decodable {
        struct Entry: Decodable {
            var id: String
            var name: String
        }
        var devices: [Entry]
        var preferred: String
    }
}

extension CefProfile {
    /// The cameras and microphones Chromium sees, and the profile's
    /// preferred ones.
    public var captureDevices: CefCaptureDevices { CefCaptureDevices(profile: self) }
}
