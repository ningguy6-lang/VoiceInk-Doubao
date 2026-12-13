import Foundation
import os

/// Manages API keys using secure Keychain storage.
final class APIKeyManager {
    static let shared = APIKeyManager()

    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "APIKeyManager")
    private let keychain = KeychainService.shared
    /// `hasAPIKey` runs once per cloud model inside SwiftUI bodies and on every recording start;
    /// each Keychain lookup is a synchronous securityd round trip on the main thread.
    /// All provider key writes go through this class, so save/delete keep the cache exact.
    private let keyPresence = OSAllocatedUnfairLock<[String: Bool]>(initialState: [:])
    private let keyValues = OSAllocatedUnfairLock<[String: String?]>(initialState: [:])
    private let mutationCounter = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    var mutationVersion: UInt64 {
        mutationCounter.withLock { $0 }
    }

    private func bumpMutationVersion() {
        mutationCounter.withLock { $0 &+= 1 }
    }

    /// Provider to Keychain identifier mapping.
    private static let providerToKeychainKey: [String: String] = [
        "groq": "groqAPIKey",
        "deepgram": "deepgramAPIKey",
        "cerebras": "cerebrasAPIKey",
        "gemini": "geminiAPIKey",
        "mistral": "mistralAPIKey",
        "elevenlabs": "elevenLabsAPIKey",
        "soniox": "sonioxAPIKey",
        "speechmatics": "speechmaticsAPIKey",
        "assemblyai": "assemblyAIAPIKey",
        "xai": "xaiAPIKey",
        "cartesia": "cartesiaAPIKey",
        "zoom scribe": "zoomScribeAPIKey",
        "doubao": "doubaoAPIKey",
        "doubaostreaming": "doubaoStreamingAPIKey",
        "openai": "openAIAPIKey",
        "anthropic": "anthropicAPIKey",
        "deepseek": "deepSeekAPIKey",
        "openrouter": "openRouterAPIKey",
    ]

    private init() {}

    // MARK: - Standard Provider API Keys

    /// Saves an API key for a provider.
    @discardableResult
    func saveAPIKey(_ key: String, forProvider provider: String) -> Bool {
        let keyIdentifier = keychainIdentifier(forProvider: provider)
        let success = keychain.save(key, forKey: keyIdentifier)
        keyPresence.withLock { _ = $0.removeValue(forKey: keyIdentifier) }
        keyValues.withLock { _ = $0.removeValue(forKey: keyIdentifier) }
        bumpMutationVersion()
        if success {
            logger.info(
                "Saved API key for provider: \(provider, privacy: .public) with key: \(keyIdentifier, privacy: .private)"
            )
        }
        return success
    }

    /// Retrieves an API key for a provider.
    func getAPIKey(forProvider provider: String) -> String? {
        let keyIdentifier = keychainIdentifier(forProvider: provider)
        if let cached = keyValues.withLock({ $0[keyIdentifier] }) {
            return cached
        }
        let value = keychain.getString(forKey: keyIdentifier)
        keyValues.withLock { $0[keyIdentifier] = value }
        keyPresence.withLock { $0[keyIdentifier] = (value?.isEmpty == false) }
        return value
    }

    /// Deletes an API key for a provider.
    @discardableResult
    func deleteAPIKey(forProvider provider: String) -> Bool {
        let keyIdentifier = keychainIdentifier(forProvider: provider)
        let success = keychain.delete(forKey: keyIdentifier)
        keyPresence.withLock { _ = $0.removeValue(forKey: keyIdentifier) }
        keyValues.withLock { _ = $0.removeValue(forKey: keyIdentifier) }
        bumpMutationVersion()
        if success {
            logger.info("Deleted API key for provider: \(provider, privacy: .public)")
        }
        return success
    }

    /// Checks if an API key exists for a provider.
    func hasAPIKey(forProvider provider: String) -> Bool {
        let keyIdentifier = keychainIdentifier(forProvider: provider)
        if let cached = keyPresence.withLock({ $0[keyIdentifier] }) {
            return cached
        }
        if let cachedValue = keyValues.withLock({ $0[keyIdentifier] }) {
            let exists = (cachedValue?.isEmpty == false)
            keyPresence.withLock { $0[keyIdentifier] = exists }
            return exists
        }
        // Only cache definite answers; a transient Keychain error is retried on the next call.
        guard let exists = keychain.exists(forKey: keyIdentifier) else { return false }
        keyPresence.withLock { $0[keyIdentifier] = exists }
        if !exists {
            keyValues.withLock { $0[keyIdentifier] = nil }
        }
        return exists
    }

    // MARK: - Custom Model API Keys

    /// Saves an API key for a custom model.
    @discardableResult
    func saveCustomModelAPIKey(_ key: String, forModelId modelId: UUID) -> Bool {
        let keyIdentifier = customModelKeyIdentifier(for: modelId)
        let success = keychain.save(key, forKey: keyIdentifier)
        keyValues.withLock { _ = $0.removeValue(forKey: keyIdentifier) }
        if success {
            logger.info("Saved API key for custom model: \(modelId.uuidString, privacy: .public)")
        }
        return success
    }

    /// Retrieves an API key for a custom model.
    func getCustomModelAPIKey(forModelId modelId: UUID) -> String? {
        let keyIdentifier = customModelKeyIdentifier(for: modelId)
        if let cached = keyValues.withLock({ $0[keyIdentifier] }) {
            return cached
        }
        let value = keychain.getString(forKey: keyIdentifier)
        keyValues.withLock { $0[keyIdentifier] = value }
        return value
    }

    /// Deletes an API key for a custom model.
    @discardableResult
    func deleteCustomModelAPIKey(forModelId modelId: UUID) -> Bool {
        let keyIdentifier = customModelKeyIdentifier(for: modelId)
        let success = keychain.delete(forKey: keyIdentifier)
        keyValues.withLock { _ = $0.removeValue(forKey: keyIdentifier) }
        if success {
            logger.info("Deleted API key for custom model: \(modelId.uuidString, privacy: .public)")
        }
        return success
    }

    // MARK: - Custom AI Provider API Keys

    @discardableResult
    func saveCustomAIProviderAPIKey(_ key: String, forProviderId providerId: UUID) -> Bool {
        let keyIdentifier = customAIProviderKeyIdentifier(for: providerId)
        let success = keychain.save(key, forKey: keyIdentifier)
        keyValues.withLock { _ = $0.removeValue(forKey: keyIdentifier) }
        if success {
            logger.info("Saved API key for custom AI provider: \(providerId.uuidString, privacy: .public)")
        }
        return success
    }

    func getCustomAIProviderAPIKey(forProviderId providerId: UUID) -> String? {
        let keyIdentifier = customAIProviderKeyIdentifier(for: providerId)
        if let cached = keyValues.withLock({ $0[keyIdentifier] }) {
            return cached
        }
        let value = keychain.getString(forKey: keyIdentifier)
        keyValues.withLock { $0[keyIdentifier] = value }
        return value
    }

    @discardableResult
    func deleteCustomAIProviderAPIKey(forProviderId providerId: UUID) -> Bool {
        let keyIdentifier = customAIProviderKeyIdentifier(for: providerId)
        let success = keychain.delete(forKey: keyIdentifier)
        keyValues.withLock { _ = $0.removeValue(forKey: keyIdentifier) }
        if success {
            logger.info("Deleted API key for custom AI provider: \(providerId.uuidString, privacy: .public)")
        }
        return success
    }

    // MARK: - Key Identifier Helpers

    /// Returns Keychain identifier for a provider (case-insensitive).
    private func keychainIdentifier(forProvider provider: String) -> String {
        let lowercased = provider.lowercased()
        if let mapped = Self.providerToKeychainKey[lowercased] {
            return mapped
        }
        return "\(lowercased)APIKey"
    }

    /// Generates Keychain identifier for custom model API key.
    private func customModelKeyIdentifier(for modelId: UUID) -> String {
        "customModel_\(modelId.uuidString)_APIKey"
    }

    private func customAIProviderKeyIdentifier(for providerId: UUID) -> String {
        "customAIProvider_\(providerId.uuidString)_APIKey"
    }
}
