import Foundation
import CryptoKit
import Security

struct ReporterProfile: Codable, Equatable {
    var first = ""
    var last = ""
    var phone = ""
    var identifier = ""
    var email = ""
    // Municipal API credentials (issue #92): optional, entered manually, stored only
    // inside this encrypted envelope, omitted from JSON entirely when blank (Android
    // SettingsCodec parity), never logged.
    var municipalSubscriptionKey = ""
    var municipalUsername = ""
    var municipalPassword = ""
    // Passport mode (issue #93): explicit compatibility mode for reporters without an
    // Israeli ID. Stored only inside this encrypted envelope, like the profile itself.
    var passportMode = false
    var passportNumber = ""

    private enum CodingKeys: String, CodingKey {
        case first, last, phone, identifier, email
        case municipalSubscriptionKey, municipalUsername, municipalPassword
        case passportMode, passportNumber
    }
    /// Missing keys decode as empty, so profiles saved before the municipal fields
    /// existed migrate silently (tested with pre-#92 JSON).
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        first = try container.decodeIfPresent(String.self, forKey: .first) ?? ""
        last = try container.decodeIfPresent(String.self, forKey: .last) ?? ""
        phone = try container.decodeIfPresent(String.self, forKey: .phone) ?? ""
        identifier = try container.decodeIfPresent(String.self, forKey: .identifier) ?? ""
        email = try container.decodeIfPresent(String.self, forKey: .email) ?? ""
        municipalSubscriptionKey = try container.decodeIfPresent(String.self, forKey: .municipalSubscriptionKey) ?? ""
        municipalUsername = try container.decodeIfPresent(String.self, forKey: .municipalUsername) ?? ""
        municipalPassword = try container.decodeIfPresent(String.self, forKey: .municipalPassword) ?? ""
        passportMode = try container.decodeIfPresent(Bool.self, forKey: .passportMode) ?? false
        passportNumber = try container.decodeIfPresent(String.self, forKey: .passportNumber) ?? ""
    }
    init(first: String = "", last: String = "", phone: String = "", identifier: String = "", email: String = "",
         municipalSubscriptionKey: String = "", municipalUsername: String = "", municipalPassword: String = "",
         passportMode: Bool = false, passportNumber: String = "") {
        self.first = first; self.last = last; self.phone = phone; self.identifier = identifier; self.email = email
        self.municipalSubscriptionKey = municipalSubscriptionKey
        self.municipalUsername = municipalUsername
        self.municipalPassword = municipalPassword
        self.passportMode = passportMode
        self.passportNumber = passportNumber
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(first, forKey: .first)
        try container.encode(last, forKey: .last)
        try container.encode(phone, forKey: .phone)
        try container.encode(identifier, forKey: .identifier)
        try container.encode(email, forKey: .email)
        if !municipalSubscriptionKey.isEmpty { try container.encode(municipalSubscriptionKey, forKey: .municipalSubscriptionKey) }
        if !municipalUsername.isEmpty { try container.encode(municipalUsername, forKey: .municipalUsername) }
        if !municipalPassword.isEmpty { try container.encode(municipalPassword, forKey: .municipalPassword) }
        if passportMode { try container.encode(passportMode, forKey: .passportMode) }
        if !passportNumber.isEmpty { try container.encode(passportNumber, forKey: .passportNumber) }
    }
}

enum ProfileError: Error { case keychain(OSStatus), corrupt, missingKey }

struct ProfileStore {
    private let service: String
    private let account: String
    private let filename: String

    // Injectable service/account/filename let security regression tests run
    // against isolated Keychain items and files; production keeps the defaults.
    static let productionService = "org.sidewalks.ParkingReporter.profile"
    static let productionAccount = "profile-aes-gcm-v1"
    static let productionFilename = "reporter-profile-v1.bin"

    init(service: String = ProfileStore.productionService,
         account: String = ProfileStore.productionAccount,
         filename: String = ProfileStore.productionFilename) {
        self.service = service
        self.account = account
        self.filename = filename
    }

    private var keyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }
    func fileURL() throws -> URL {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                             appropriateFor: nil, create: true)
        return dir.appendingPathComponent(filename)
    }
    private func key(create: Bool) throws -> SymmetricKey {
        var query = keyQuery
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess {
            guard let bytes = result as? Data, bytes.count == 32 else { throw ProfileError.corrupt }
            return SymmetricKey(data: bytes)
        }
        guard status == errSecItemNotFound else { throw ProfileError.keychain(status) }
        guard create else { throw ProfileError.missingKey }
        let key = SymmetricKey(size: .bits256)
        var item = keyQuery
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        if added == errSecDuplicateItem { return try self.key(create: false) }
        guard added == errSecSuccess else { throw ProfileError.keychain(added) }
        return key
    }
    private let context = Data("parking-local-profile-v1".utf8)
    func load() throws -> ReporterProfile {
        let file = try fileURL()
        guard FileManager.default.fileExists(atPath: file.path) else { return ReporterProfile() }
        let bytes = try Data(contentsOf: file)
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key(create: false), authenticating: context)
        return try JSONDecoder().decode(ReporterProfile.self, from: plain)
    }
    func save(_ profile: ReporterProfile) throws {
        let file = try fileURL()
        // A missing key must not silently replace a key protecting an existing profile.
        let exists = FileManager.default.fileExists(atPath: file.path)
        let sealed = try AES.GCM.seal(JSONEncoder().encode(profile), using: key(create: !exists), authenticating: context)
        guard let bytes = sealed.combined else { throw ProfileError.corrupt }
        try bytes.write(to: file, options: [.atomic, .completeFileProtection])
        var resource = file
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try resource.setResourceValues(values)
    }
    func delete() throws {
        let file = try fileURL()
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        let status = SecItemDelete(keyQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ProfileError.keychain(status) }
    }
}
