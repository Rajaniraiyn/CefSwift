import CefKit
import Foundation

/// The addresses and payment cards Chromium's autofill keeps for a
/// profile: what `chrome://settings/addresses` and `…/payments` list.
///
/// ```swift
/// for address in try await profile.autofill.addresses() {
///     print(address.label, address[.email] ?? "")
/// }
/// let cards = try await profile.autofill.paymentCards()   // no card numbers
/// ```
///
/// Addresses can be saved and removed. Payment cards are read only, and
/// without their numbers: a browser shows their labels (`Visa ••••1111`)
/// and sends the user to `chrome://settings/payments` to change them.
/// Chromium fills both into forms of Chrome-style pages while
/// ``CefPreferences/Key/fillsAddresses`` and
/// ``CefPreferences/Key/fillsPaymentCards`` are on.
///
/// Calls go to `chrome.autofillPrivate` on `chrome://settings` in a hidden
/// service host: not available in an incognito profile.
@MainActor
public struct CefAutofill {
    /// A saved address: a name, an email address, a postal address and a
    /// phone number, any of which can be empty.
    public struct Address: Sendable, Hashable, Identifiable {
        /// One of Chromium's address fields (`autofillPrivate.FieldType`).
        public struct Field: RawRepresentable, Sendable, Hashable {
            public let rawValue: String
            public init(rawValue: String) { self.rawValue = rawValue }

            public static let fullName = Self(rawValue: "NAME_FULL")
            public static let honorificPrefix = Self(rawValue: "NAME_HONORIFIC_PREFIX")
            public static let company = Self(rawValue: "COMPANY_NAME")
            public static let streetAddress = Self(rawValue: "ADDRESS_HOME_STREET_ADDRESS")
            public static let city = Self(rawValue: "ADDRESS_HOME_CITY")
            public static let dependentLocality = Self(rawValue: "ADDRESS_HOME_DEPENDENT_LOCALITY")
            public static let state = Self(rawValue: "ADDRESS_HOME_STATE")
            public static let postalCode = Self(rawValue: "ADDRESS_HOME_ZIP")
            public static let sortingCode = Self(rawValue: "ADDRESS_HOME_SORTING_CODE")
            /// The country, as an ISO 3166 code (`GB`).
            public static let country = Self(rawValue: "ADDRESS_HOME_COUNTRY")
            public static let phone = Self(rawValue: "PHONE_HOME_WHOLE_NUMBER")
            public static let email = Self(rawValue: "EMAIL_ADDRESS")
        }

        /// Chromium's identifier for it.
        public var id: String
        /// The fields with a value, by Chromium's field types.
        public var fields: [Field: String]
        /// The one-line summary Chromium shows for it (`Ada Lovelace`).
        public var label: String
        /// The rest of the summary (`, London`).
        public var sublabel: String

        public subscript(field: Field) -> String? { fields[field] }

        /// A new address for ``CefAutofill/save(_:)``, or a value for
        /// previews and tests.
        public init(id: String = "", fields: [Field: String], label: String = "", sublabel: String = "") {
            self.id = id
            self.fields = fields
            self.label = label
            self.sublabel = sublabel
        }
    }

    /// A saved payment card, without its number.
    public struct PaymentCard: Sendable, Hashable, Identifiable {
        /// Chromium's identifier for it.
        public var id: String
        /// The name on the card.
        public var cardholderName: String
        /// The card's network, as Chromium names it (`visaCC`, `masterCardCC`).
        public var network: String
        public var expirationMonth: Int?
        public var expirationYear: Int?
        public var nickname: String
        /// What Chromium shows for it (`Visa ••••1111`).
        public var label: String
        /// Whether it is kept on this Mac rather than in a Google account.
        public var isLocal: Bool

        /// Creates a value of your own, for previews and tests.
        public init(
            id: String, cardholderName: String = "", network: String = "", expirationMonth: Int? = nil,
            expirationYear: Int? = nil, nickname: String = "", label: String = "", isLocal: Bool = true
        ) {
            self.id = id
            self.cardholderName = cardholderName
            self.network = network
            self.expirationMonth = expirationMonth
            self.expirationYear = expirationYear
            self.nickname = nickname
            self.label = label
            self.isLocal = isLocal
        }
    }

    let profile: CefProfile

    /// The saved addresses.
    public func addresses() async throws -> [Address] {
        try await call("s => chrome.autofillPrivate.getAddressList()", [:], as: [AddressRecord].self, isIdempotent: true)
            .map(\.address)
    }

    /// Saves `address`: a new one when its `id` is empty, or changes the
    /// saved one with its `id`. Returns once Chromium lists it. Chromium
    /// saves nothing while ``CefPreferences/Key/fillsAddresses`` is off.
    public func save(_ address: Address) async throws {
        let fields = address.fields.sorted { $0.key.rawValue < $1.key.rawValue }.map { field, value -> CefJSON in
            ["type": .string(field.rawValue), "value": .string(value)]
        }
        var entry: [String: CefJSON] = ["fields": .array(fields)]
        if !address.id.isEmpty { entry["guid"] = .string(address.id) }
        let count = try await addresses().count
        _ = try await call("""
            (s, a) => s.autofillSettled(list => a.entry.guid ? true : list.length > a.count,
                                        () => chrome.autofillPrivate.saveAddress(a.entry))
            """, ["entry": .object(entry), "count": .number(Double(count))], as: Bool.self, isIdempotent: false)
    }

    /// Removes the saved address, and returns once Chromium no longer
    /// lists it.
    public func remove(_ address: Address) async throws {
        _ = try await call("""
            (s, a) => s.autofillSettled(list => !list.some(entry => entry.guid === a.id),
                                        () => chrome.autofillPrivate.removeAddress(a.id))
            """, ["id": .string(address.id)], as: Bool.self, isIdempotent: false)
    }

    /// The saved payment cards, without their numbers.
    public func paymentCards() async throws -> [PaymentCard] {
        // The numbers stay in the host: only these fields are copied out.
        try await call("""
            s => chrome.autofillPrivate.getCreditCardList().then(cards => cards.map(c => ({
              guid: c.guid ?? '', name: c.name ?? '', network: c.network ?? '', nickname: c.nickname ?? '',
              month: c.expirationMonth ?? '', year: c.expirationYear ?? '',
              label: c.metadata?.summaryLabel ?? '', isLocal: c.metadata?.isLocal ?? true,
            })))
            """, [:], as: [CardRecord].self, isIdempotent: true).map(\.card)
    }

    /// Changes to the addresses or cards: one value per change, the newest
    /// kept, while the settings host runs (a call starts it).
    public var changes: AsyncStream<Void> {
        profile.settingsChanges(ChromiumSettingsServices.settings, "autofill-changed")
    }

    private struct AddressRecord: Decodable {
        struct Field: Decodable {
            var type: String
            var value: String?
        }
        struct Metadata: Decodable {
            var summaryLabel: String?
            var summarySublabel: String?
        }
        var guid: String?
        var fields: [Field]
        var metadata: Metadata?

        var address: Address {
            var values: [Address.Field: String] = [:]
            for field in fields {
                if let value = field.value, !value.isEmpty { values[Address.Field(rawValue: field.type)] = value }
            }
            return Address(id: guid ?? "", fields: values, label: metadata?.summaryLabel ?? "",
                           sublabel: metadata?.summarySublabel ?? "")
        }
    }

    private struct CardRecord: Decodable {
        var guid: String
        var name: String
        var network: String
        var nickname: String
        var month: String
        var year: String
        var label: String
        var isLocal: Bool

        var card: PaymentCard {
            PaymentCard(id: guid, cardholderName: name, network: network, expirationMonth: Int(month),
                        expirationYear: Int(year), nickname: nickname, label: label, isLocal: isLocal)
        }
    }

    private func call<Result: Decodable & Sendable>(
        _ function: String, _ arguments: CefJSON, as type: Result.Type, isIdempotent: Bool
    ) async throws -> Result {
        try await profile.settingsCall(
            ChromiumSettingsServices.settings, function, arguments, as: type, isIdempotent: isIdempotent,
            feature: "autofill is")
    }
}

extension CefProfile {
    /// The addresses and payment cards Chromium's autofill keeps for the
    /// profile.
    public var autofill: CefAutofill { CefAutofill(profile: self) }
}
