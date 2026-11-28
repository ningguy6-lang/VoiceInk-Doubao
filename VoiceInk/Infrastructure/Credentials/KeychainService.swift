import Foundation
import Security
import os

/// Stores credentials locally without iCloud synchronization.
///
/// In `LOCAL_BUILD` (ad-hoc signed builds without an Apple Developer certificate), macOS Login Keychain
/// repeatedly triggers `SecurityAgent` password prompts on every read/rebuild because ad-hoc binaries
/// only have a mutable `cdhash`. Local builds therefore store credentials in an owner-only (`0600`)
/// local file under Application Support, while signed production builds use the local Data Protection Keychain.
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
        private let localStoreLock = OSAllocatedUnfairLock<[String: String]?>(initialState: nil)
        private let defaults = UserDefaults.standard
        private let legacyLocalPrefix = "LocalKeychain_"
        private let localStoreDirectoryURL: URL = {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            return appSupport.appendingPathComponent("com.prakashjoshipax.VoiceInk", isDirectory: true)
        }()
        private var localStoreFileURL: URL {
            localStoreDirectoryURL.appendingPathComponent("local-credentials.json", isDirectory: false)
        }
    #else
        private let service = "com.prakashjoshipax.VoiceInk"
    #endif

    private init() {}

    // MARK: - Public API

    /// Saves a string value locally.
    @discardableResult
    func save(
        _ value: String,
        forKey key: String,
        accessibility: Accessibility? = nil
    ) -> Bool {
        guard let data = value.data(using: .utf8) else {
            logger.error("Failed to convert value to data for key: \(key, privacy: .public)")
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
            let encoded = data.base64EncodedString()
            let saved = localStoreLock.withLock { cache -> Bool in
                var store = loadLocalStoreLocked(&cache)
                store[key] = encoded
                guard persistLocalStoreLocked(store) else {
                    return false
                }
                cache = store
                return true
            }
            if saved {
                removeLegacyLocalFallback(forKey: key)
                logger.info("Successfully saved local credential for key: \(key, privacy: .public)")
            }
            return saved
        #else
            let query = baseQuery(forKey: key)
            var attributes: [String: Any] = [kSecValueData as String: data]
            applyAccessibility(accessibility, to: &attributes)
            let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)

            if updateStatus == errSecSuccess {
                logger.info("Successfully updated keychain item for key: \(key, privacy: .public)")
                return true
            }

            guard updateStatus == errSecItemNotFound else {
                logger.error(
                    "Failed to update keychain item for key: \(key, privacy: .public), status: \(updateStatus, privacy: .public)"
                )
                return false
            }

            var addQuery = query
            addQuery[kSecValueData as String] = data
            applyAccessibility(accessibility, to: &addQuery)
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)

            if addStatus == errSecSuccess {
                logger.info("Successfully saved keychain item for key: \(key, privacy: .public)")
                return true
            }

            if addStatus == errSecDuplicateItem {
                let retryStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
                if retryStatus == errSecSuccess {
                    logger.info("Successfully updated concurrently created keychain item for key: \(key, privacy: .public)")
                    return true
                }

                logger.error(
                    "Failed to update concurrently created keychain item for key: \(key, privacy: .public), status: \(retryStatus, privacy: .public)"
                )
                return false
            }

            logger.error(
                "Failed to save keychain item for key: \(key, privacy: .public), status: \(addStatus, privacy: .public)"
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
                logger.error("Failed to decode credential string for key: \(key, privacy: .public)")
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
            let encoded = localStoreLock.withLock { cache -> String? in
                let store = loadLocalStoreLocked(&cache)
                return store[key]
            }
            if let encoded {
                guard let data = Data(base64Encoded: encoded) else {
                    logger.error("Local credential store returned invalid base64 for key: \(key, privacy: .public)")
                    return .unavailable(errSecDecode)
                }
                return .value(data)
            }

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
                    logger.error("Keychain returned invalid data for key: \(key, privacy: .public)")
                    return .unavailable(errSecDecode)
                }
                return .value(data)
            }

            if status == errSecItemNotFound {
                return .notFound
            }

            logger.error(
                "Failed to retrieve keychain item for key: \(key, privacy: .public), status: \(status, privacy: .public)"
            )
            return .unavailable(status)
        #endif
    }

    /// Deletes an item.
    @discardableResult
    func delete(forKey key: String) -> Bool {
        #if LOCAL_BUILD
            let removed = localStoreLock.withLock { cache -> Bool in
                var store = loadLocalStoreLocked(&cache)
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
                logger.info("Successfully deleted local credential for key: \(key, privacy: .public)")
            }
            return removed
        #else
            let query = baseQuery(forKey: key)
            let status = SecItemDelete(query as CFDictionary)

            if status == errSecSuccess || status == errSecItemNotFound {
                if status == errSecSuccess {
                    logger.info("Successfully deleted keychain item for key: \(key, privacy: .public)")
                }
                return true
            } else {
                logger.error(
                    "Failed to delete keychain item for key: \(key, privacy: .public), status: \(status, privacy: .public)"
                )
                return false
            }
        #endif
    }

    /// Checks if a key exists. Returns nil when Keychain can't answer
    /// (for example while it's locked), so callers can tell that apart from a missing key.
    func exists(forKey key: String) -> Bool? {
        #if LOCAL_BUILD
            let present = localStoreLock.withLock { cache -> Bool in
                let store = loadLocalStoreLocked(&cache)
                return store[key] != nil
            }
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
                    "Failed to check keychain item for key: \(key, privacy: .public), status: \(status, privacy: .public)"
                )
                return nil
            }
        #endif
    }

    // MARK: - Private Helpers

    #if LOCAL_BUILD
        private func loadLocalStoreLocked(_ cache: inout [String: String]?) -> [String: String] {
            if let cache {
                return cache
            }

            guard let data = try? Data(contentsOf: localStoreFileURL),
                let decoded = try? JSONDecoder().decode([String: String].self, from: data)
            else {
                let empty: [String: String] = [:]
                cache = empty
                return empty
            }

            cache = decoded
            return decoded
        }

        private func persistLocalStoreLocked(_ store: [String: String]) -> Bool {
            let fileManager = FileManager.default
            do {
                try fileManager.createDirectory(
                    at: localStoreDirectoryURL,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: localStoreDirectoryURL.path)
                let data = try JSONEncoder().encode(store)
                try data.write(to: localStoreFileURL, options: [.atomic])
                try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: localStoreFileURL.path)
                return true
            } catch {
                logger.error("Failed to persist local credentials: \(error.localizedDescription, privacy: .public)")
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
