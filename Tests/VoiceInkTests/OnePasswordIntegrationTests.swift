// SPDX-License-Identifier: GPL-3.0-or-later
#if LOCAL_BUILD
import Foundation
import Testing
import os
@testable import VoiceInk

struct OnePasswordIntegrationTests {
    private static let master = String(repeating: "a7", count: 28)
    private static let item = #"{"id":"abcdefghijklmnopqrstuvwxyz","vault":{"id":"12345678901234567890123456"}}"#
    private static let demo = OnePasswordClient { arguments, input in
        #expect(input == nil)
        if arguments.first == "read" { return master }
        #expect(arguments.prefix(2) == ["item", "create"])
        return item
    }

    private final class Fixture {
        let name = "VoiceInkVaultTest.\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var file: URL { directory.appendingPathComponent("local-credentials.json") }
        var defaults: UserDefaults { UserDefaults(suiteName: name)! }
        var store: KeychainService { KeychainService(localDirectory: directory, defaults: defaults, domain: name) }
        deinit {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test func setupMigratesBothFormatsAndOnlyUnlocksOncePerSession() async throws {
        let fixture = Fixture()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let transport = OnePasswordClient { args, input in
            calls.withLock { $0 += 1 }
            return try await Self.demo.transport(args, input)
        }
        let old = fixture.store
        #expect(old.save("fixture-api-key", forKey: "doubao"))
        fixture.defaults.set(Data([0, 1, 2]), forKey: "LocalKeychain_legacy")
        let service = fixture.store
        try await service.prepareLocalCredentials(using: transport, enable: true)
        #expect(calls.withLock { $0 } == 2)
        #expect(service.isProtected)
        #expect(service.getString(forKey: "doubao") == "fixture-api-key")
        #expect(service.getData(forKey: "legacy") == Data([0, 1, 2]))
        #expect(fixture.defaults.object(forKey: "LocalKeychain_legacy") == nil)
        #expect(service.save("new-secret", forKey: "custom"))
        #expect(service.delete(forKey: "legacy"))
        let encrypted = try Data(contentsOf: fixture.file)
        for value in ["doubao", "custom", Self.master, Data("fixture-api-key".utf8).base64EncodedString()] {
            #expect(encrypted.range(of: Data(value.utf8)) == nil)
        }
        #expect(try LocalCredentialCipher.reference(in: encrypted) != nil)
        let restarted = fixture.store
        #expect(restarted.getString(forKey: "custom") == nil)
        #expect(!restarted.save("bad", forKey: "custom"))
        try await restarted.prepareLocalCredentials(using: transport, enable: false)
        try await restarted.prepareLocalCredentials(using: transport, enable: false)
        for _ in 0..<100 {
            #expect(restarted.getString(forKey: "custom") == "new-secret")
        }
        #expect(calls.withLock { $0 } == 3)
        #expect(try restarted.backupItems().count == 2)
        #expect(try Data(contentsOf: fixture.file) == encrypted)
    }

    @Test func canceledSetupKeepsOriginalAndRetriesOnlyTheRead() async throws {
        let fixture = Fixture()
        #expect(fixture.store.save("original", forKey: "test"))
        let raw = try Data(contentsOf: fixture.file)
        let cancel = OnePasswordClient { args, _ in
            if args.first == "read" { throw CancellationError() }
            return Self.item
        }
        await #expect(throws: CancellationError.self) {
            try await fixture.store.prepareLocalCredentials(using: cancel, enable: true)
        }
        #expect(try Data(contentsOf: fixture.file) == raw)
        let restarted = fixture.store
        try await restarted.prepareLocalCredentials(using: OnePasswordClient { args, _ in
            #expect(args.first == "read")
            return Self.master
        }, enable: true)
        #expect(restarted.getString(forKey: "test") == "original")
    }

    @Test func modifiedCiphertextWrongKeyAndDowngradeCannotOverwriteData() async throws {
        let fixture = Fixture()
        try await fixture.store.prepareLocalCredentials(using: Self.demo, enable: true)
        var bytes = try Data(contentsOf: fixture.file)
        let wrong = OnePasswordClient { _, _ in String(repeating: "z", count: 56) }
        await #expect(throws: CredentialProtectionError.self) {
            try await fixture.store.prepareLocalCredentials(using: wrong, enable: false)
        }
        #expect(try Data(contentsOf: fixture.file) == bytes)
        bytes[bytes.count - 1] ^= 1
        for changed in [bytes, Data("{}".utf8)] {
            try changed.write(to: fixture.file)
            let restored = fixture.store
            await #expect(throws: CredentialProtectionError.self) {
                try await restored.prepareLocalCredentials(using: Self.demo, enable: true)
            }
            #expect(!restored.save("no", forKey: "x"))
            #expect(try Data(contentsOf: fixture.file) == changed)
        }
    }

    private static let login = BackupServerLogin(address: "https://dav.invalid/dir/", username: "user", password: "")
    private static let values = #"[{"label":"webdavPassword","type":"CONCEALED","value":"dav-secret"},{"label":"webdavURL","type":"STRING","value":"https://dav.invalid/dir/"},{"label":"webdavUsername","type":"STRING","value":"user"},{"label":"backupPassword","type":"CONCEALED","value":"zip-secret"}]"#

    @Test @MainActor func listAndPreviewShareOneRequestAndNextOperationIsFresh() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let session = BackupVaultSession(vault: BackupVault(client: OnePasswordClient { arguments, input in
            calls.withLock { $0 += 1 }
            #expect(input == nil)
            #expect(arguments.contains("label=webdavURL,label=webdavUsername,label=webdavPassword,label=backupPassword"))
            return Self.values
        }))
        _ = try await session.access(.encryptedRemote, login: Self.login, reference: "", listing: true)
        let value = try await session.access(.encryptedRemote, login: Self.login, reference: "", preview: true)
        #expect(value.login == "dav-secret" && value.backup == "zip-secret")
        #expect(calls.withLock { $0 } == 1)
        _ = try await session.access(.encryptedRemote, login: Self.login, reference: "")
        #expect(calls.withLock { $0 } == 2)
    }

    @Test func serverIsBoundToDestinationAndLocalBackupOnlyReadsOneField() async throws {
        let vault = BackupVault(client: OnePasswordClient { _, _ in Self.values })
        let different = BackupServerLogin(address: "https://elsewhere.invalid/d/", username: "user", password: "")
        await #expect(throws: CredentialProtectionError.self) {
            _ = try await vault.fetch(.encryptedRemote, reference: "", login: different)
        }
        let local = BackupVault(client: OnePasswordClient { args, _ in
            #expect(args.contains("label=backupPassword"))
            return #"{"label":"backupPassword","value":"only-local","type":"CONCEALED"}"#
        })
        let result = try await local.fetch(.encryptedLocal, reference: "", login: different)
        #expect(result.login.isEmpty && result.backup == "only-local")
    }

    @Test func backupCreationDoesNotExposeSecretsInArguments() async throws {
        let vault = BackupVault(client: OnePasswordClient { args, input in
            #expect(args.contains("-"))
            #expect(!args.joined().contains("fixture"))
            #expect(input?.contains("fixture-login") == true)
            #expect(input?.contains("fixture-backup") == true)
            return Self.item
        })
        let ref = try await vault.create(login: .init(address: Self.login.address, username: "user", password: "fixture-login"),
                                         backupPassword: "fixture-backup")
        #expect(ref == "12345678901234567890123456/abcdefghijklmnopqrstuvwxyz")
    }
}
#endif
