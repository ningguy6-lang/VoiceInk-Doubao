import Darwin
import Foundation
import Security
import os

/// The local build uses an encrypted file when linked to 1Password.
/// Its key is installed once, before app services and API key caches exist.
final class KeychainService {
    static let shared = KeychainService()

    enum Accessibility {
        case afterFirstUnlockThisDeviceOnly

        fileprivate var value: CFString {
            switch self {
            case .afterFirstUnlockThisDeviceOnly:
                return kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
        }
    }

    enum ReadResult<Value> {
        case value(Value)
        case notFound
        case unavailable(OSStatus)
    }

    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "KeychainService")

    #if LOCAL_BUILD
        private let localStoreLock = OSAllocatedUnfairLock<[String: Data]?>(initialState: nil)
        private let defaults: UserDefaults
        private let defaultsDomain: String
        private let legacyLocalPrefix = "LocalKeychain_"
        private let localFile: LocalCredentialFile
        // Accessed only while holding localStoreLock.
        private var cipher: LocalCredentialCipher?
        static let protectionPreference = "VoiceInk.security.onePasswordEnabled"
        static let setupPreference = "VoiceInk.security.onePasswordSetup"
        private static let pendingReference = "VoiceInk.security.onePasswordPendingRef"
    #else
        private let service = "com.prakashjoshipax.VoiceInk"
    #endif

    #if LOCAL_BUILD
        init(localDirectory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("com.prakashjoshipax.VoiceInk", isDirectory: true),
             defaults: UserDefaults = .standard, domain: String = Bundle.main.bundleIdentifier!) {
            self.localFile = LocalCredentialFile(directory: localDirectory)
            self.defaults = defaults
            self.defaultsDomain = domain
        }
    #else
        private init() {}
    #endif

    // MARK: - Public API

    /// Saves a string value locally.
    @discardableResult
    func save(
        _ value: String,
        forKey key: String,
        accessibility: Accessibility? = nil
    ) -> Bool {
        guard let data = value.data(using: .utf8) else {
            logger.error("Failed to convert value to data for key: \(key, privacy: .private)")
            return false
        }
        return save(data: data, forKey: key, accessibility: accessibility)
    }

    /// Saves data locally.
    @discardableResult
    func save(
        data: Data,
        forKey key: String,
        accessibility: Accessibility? = nil
    ) -> Bool {
        #if LOCAL_BUILD
            let saved = localStoreLock.withLock { cache -> Bool in
                guard var store = try? loadLocalStoreLocked(&cache, refresh: true) else { return false }
                store[key] = data
                guard persistLocalStoreLocked(store) else {
                    return false
                }
                cache = store
                return true
            }
            if saved {
                removeLegacyLocalFallback(forKey: key)
                logger.info("Successfully saved local credential for key: \(key, privacy: .private)")
            }
            return saved
        #else
            let query = baseQuery(forKey: key)
            var attributes: [String: Any] = [kSecValueData as String: data]
            applyAccessibility(accessibility, to: &attributes)
            let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)

            if updateStatus == errSecSuccess {
                logger.info("Successfully updated keychain item for key: \(key, privacy: .private)")
                return true
            }

            guard updateStatus == errSecItemNotFound else {
                logger.error(
                    "Failed to update keychain item for key: \(key, privacy: .private), status: \(updateStatus, privacy: .public)"
                )
                return false
            }

            var addQuery = query
            addQuery[kSecValueData as String] = data
            applyAccessibility(accessibility, to: &addQuery)
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)

            if addStatus == errSecSuccess {
                logger.info("Successfully saved keychain item for key: \(key, privacy: .private)")
                return true
            }

            if addStatus == errSecDuplicateItem {
                let retryStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
                if retryStatus == errSecSuccess {
                    logger.info("Successfully updated concurrently created keychain item for key: \(key, privacy: .private)")
                    return true
                }

                logger.error(
                    "Failed to update concurrently created keychain item for key: \(key, privacy: .private), status: \(retryStatus, privacy: .public)"
                )
                return false
            }

            logger.error(
                "Failed to save keychain item for key: \(key, privacy: .private), status: \(addStatus, privacy: .public)"
            )
            return false
        #endif
    }

    /// Retrieves a string value.
    func getString(forKey key: String) -> String? {
        guard let data = getData(forKey: key) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Retrieves a string while distinguishing missing data from unavailable storage.
    func readString(forKey key: String) -> ReadResult<String> {
        switch readData(forKey: key) {
        case .value(let data):
            guard let value = String(data: data, encoding: .utf8) else {
                logger.error("Failed to decode credential string for key: \(key, privacy: .private)")
                return .unavailable(errSecDecode)
            }
            return .value(value)
        case .notFound:
            return .notFound
        case .unavailable(let status):
            return .unavailable(status)
        }
    }

    /// Retrieves data.
    func getData(forKey key: String) -> Data? {
        guard case .value(let data) = readData(forKey: key) else {
            return nil
        }
        return data
    }

    /// Retrieves data while preserving the Security framework status.
    func readData(forKey key: String) -> ReadResult<Data> {
        #if LOCAL_BUILD
            let snapshot = localStoreLock.withLock { cache in
                try? loadLocalStoreLocked(&cache)
            }
            guard let snapshot else { return .unavailable(errSecDecode) }
            if let data = snapshot[key] { return .value(data) }

            if let legacyData = defaults.data(forKey: legacyLocalPrefix + key) {
                _ = save(data: legacyData, forKey: key)
                return .value(legacyData)
            }
            return .notFound
        #else
            var query = baseQuery(forKey: key)
            query[kSecReturnData as String] = kCFBooleanTrue
            query[kSecMatchLimit as String] = kSecMatchLimitOne

            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)

            if status == errSecSuccess {
                guard let data = result as? Data else {
                    logger.error("Keychain returned invalid data for key: \(key, privacy: .private)")
                    return .unavailable(errSecDecode)
                }
                return .value(data)
            }

            if status == errSecItemNotFound {
                return .notFound
            }

            logger.error(
                "Failed to retrieve keychain item for key: \(key, privacy: .private), status: \(status, privacy: .public)"
            )
            return .unavailable(status)
        #endif
    }

    /// Deletes an item.
    @discardableResult
    func delete(forKey key: String) -> Bool {
        #if LOCAL_BUILD
            let removed = localStoreLock.withLock { cache -> Bool in
                guard var store = try? loadLocalStoreLocked(&cache, refresh: true) else { return false }
                if store.removeValue(forKey: key) != nil {
                    guard persistLocalStoreLocked(store) else {
                        return false
                    }
                    cache = store
                }
                return true
            }
            if removed {
                removeLegacyLocalFallback(forKey: key)
                logger.info("Successfully deleted local credential for key: \(key, privacy: .private)")
            }
            return removed
        #else
            let query = baseQuery(forKey: key)
            let status = SecItemDelete(query as CFDictionary)

            if status == errSecSuccess || status == errSecItemNotFound {
                if status == errSecSuccess {
                    logger.info("Successfully deleted keychain item for key: \(key, privacy: .private)")
                }
                return true
            } else {
                logger.error(
                    "Failed to delete keychain item for key: \(key, privacy: .private), status: \(status, privacy: .public)"
                )
                return false
            }
        #endif
    }

    /// Checks if a key exists. Returns nil when Keychain can't answer
    /// (for example while it's locked), so callers can tell that apart from a missing key.
    func exists(forKey key: String) -> Bool? {
        #if LOCAL_BUILD
            let present = localStoreLock.withLock { cache -> Bool? in
                guard let store = try? loadLocalStoreLocked(&cache) else { return nil }
                return store[key] != nil
            }
            guard let present else { return nil }
            if present {
                return true
            }
            return defaults.data(forKey: legacyLocalPrefix + key) != nil
        #else
            var query = baseQuery(forKey: key)
            query[kSecReturnData as String] = kCFBooleanFalse

            let status = SecItemCopyMatching(query as CFDictionary, nil)
            switch status {
            case errSecSuccess:
                return true
            case errSecItemNotFound:
                return false
            default:
                logger.error(
                    "Failed to check keychain item for key: \(key, privacy: .private), status: \(status, privacy: .public)"
                )
                return nil
            }
        #endif
    }

    /// The same portable representation is used by signed and local builds.
    /// Enumerate this service only, including credentials for custom providers.
    func backupItems() throws -> [String: Data] {
        #if LOCAL_BUILD
            return try localStoreLock.withLock { cache in
                let domain = defaults.persistentDomain(forName: defaultsDomain) ?? [:]
                var items = domain.reduce(into: [String: Data]()) { result, item in
                    if item.key.hasPrefix(legacyLocalPrefix), let bytes = item.value as? Data {
                        result[String(item.key.dropFirst(legacyLocalPrefix.count))] = bytes
                    }
                }
                let saved = try loadLocalStoreLocked(&cache, refresh: true)
                items.merge(saved) { _, new in new }
                return items
            }
        #else
            var query = baseQuery(forKey: "")
            query.removeValue(forKey: kSecAttrAccount as String)
            query[kSecMatchLimit as String] = kSecMatchLimitAll
            query[kSecReturnAttributes as String] = true
            query[kSecReturnData as String] = true
            var output: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &output)
            if status == errSecItemNotFound { return [:] }
            guard status == errSecSuccess, let rows = output as? [[String: Any]] else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(status == errSecSuccess ? errSecDecode : status))
            }
            var items: [String: Data] = [:]
            for row in rows {
                guard let key = row[kSecAttrAccount as String] as? String,
                    let data = row[kSecValueData as String] as? Data
                else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode)) }
                items[key] = data
            }
            return items
        #endif
    }

    func replaceBackupItems(_ items: [String: Data]) throws {
        #if LOCAL_BUILD
            try localStoreLock.withLock { cache in
                guard persistLocalStoreLocked(items) else { throw CocoaError(.fileWriteUnknown) }
                cache = items
            }
            let domain = defaults.persistentDomain(forName: defaultsDomain) ?? [:]
            for key in domain.keys where key.hasPrefix(legacyLocalPrefix) {
                defaults.removeObject(forKey: key)
            }
        #else
            let old = try backupItems()
            for (key, bytes) in items where old[key] != bytes {
                guard save(data: bytes, forKey: key, accessibility: .afterFirstUnlockThisDeviceOnly) else {
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
            for key in old.keys where items[key] == nil {
                guard delete(forKey: key) else { throw CocoaError(.fileWriteNoPermission) }
            }
        #endif
    }

    // MARK: - Private Helpers

    #if LOCAL_BUILD
        // A legacy JSON store is only used until the user enables protection.
        // Never reinterpret an unreadable store as empty.
        private func loadLocalStoreLocked(
            _ cache: inout [String: Data]?, refresh: Bool = false
        ) throws -> [String: Data] {
            if !refresh, let cache { return cache }
            cache = nil
            guard cipher != nil || !defaults.bool(forKey: Self.protectionPreference) else {
                throw CredentialProtectionError.unreadable
            }
            let decoded = try localFile.read(using: cipher)
            cache = decoded
            return decoded
        }

        private func persistLocalStoreLocked(_ store: [String: Data]) -> Bool {
            do {
                guard cipher != nil || !defaults.bool(forKey: Self.protectionPreference) else { return false }
                try localFile.write(store, using: cipher)
                return true
            } catch {
                logger.error("Failed to persist local credentials: \(error.localizedDescription, privacy: .private)")
                return false
            }
        }

        private func removeLegacyLocalFallback(forKey key: String) {
            defaults.removeObject(forKey: legacyLocalPrefix + key)
        }
    #else
        /// Creates a local-only base Keychain query.
        private func baseQuery(forKey key: String) -> [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: key,
                kSecUseDataProtectionKeychain as String: true,
            ]
        }

        private func applyAccessibility(_ accessibility: Accessibility?, to attributes: inout [String: Any]) {
            if let accessibility {
                attributes[kSecAttrAccessible as String] = accessibility.value
            }
        }
    #endif
}

#if LOCAL_BUILD
extension KeychainService {
    var isProtected: Bool { localStoreLock.withLock { _ in cipher != nil } }

    /// No asynchronous work occurs with the store lock held. Nothing is committed
    /// until the newly created key has been read back through the official client.
    func prepareLocalCredentials(using client: OnePasswordClient, enable: Bool,
                                 recoveryDirectory: URL? = nil) async throws {
        if isProtected { return }
        let original = try localFile.readRaw()
        let recovery = try recoveryDirectory.flatMap { try LocalCredentialFile(directory: $0).readRaw() }
        let originalReference = try original.flatMap(LocalCredentialCipher.reference)
        let recoveryReference = try recovery.flatMap(LocalCredentialCipher.reference)
        let enforced = defaults.bool(forKey: Self.protectionPreference)
        let pending = defaults.stringArray(forKey: Self.pendingReference)
        let setup = enable || defaults.bool(forKey: Self.setupPreference)
        if let ref = originalReference ?? recoveryReference {
            let key = try await client.unlock(ref)
            guard let bytes = originalReference == nil ? recovery : original else {
                throw CredentialProtectionError.unreadable
            }
            let items = try key.open(bytes)
            try localStoreLock.withLock { cached in
                guard try localFile.readRaw() == original else { throw CredentialProtectionError.changed }
                cipher = key
                cached = items
            }
        } else {
            guard !enforced else { throw CredentialProtectionError.unreadable }
            guard setup || pending != nil else { return }
            guard recoveryDirectory == nil else { throw CredentialProtectionError.changed }
            // Validate all legacy values before asking 1Password to create anything.
            let legacy = try backupItems()
            let ref: OnePasswordItemID
            if let pending {
                guard pending.count == 2 else { throw CredentialProtectionError.invalidItem }
                ref = try OnePasswordItemID(vault: pending[0], item: pending[1])
            } else {
                ref = try await client.createMaster()
                defaults.set([ref.vault, ref.item], forKey: Self.pendingReference)
            }
            let key = try await client.unlock(ref)
            try Task.checkCancellation()
            try localStoreLock.withLock { cached in
                guard try localFile.readRaw() == original else { throw CredentialProtectionError.changed }
                try localFile.write(legacy, using: key)
                cipher = key
                cached = legacy
            }
        }
        defaults.set(true, forKey: Self.protectionPreference)
        defaults.removeObject(forKey: Self.pendingReference)
        defaults.removeObject(forKey: Self.setupPreference)
        let domain = defaults.persistentDomain(forName: defaultsDomain) ?? [:]
        for key in domain.keys where key.hasPrefix(legacyLocalPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
}
#endif
