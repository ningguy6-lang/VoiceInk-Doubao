// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Testing
@testable import VoiceInk

struct PrivacyBoundaryTests {
    @Test func logFilesArePrivateAndNeverOverwriteExistingPaths() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try LogExporter.writePrivate(Data("report".utf8), to: url)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(throws: (any Error).self) { try LogExporter.writePrivate(Data("other".utf8), to: url) }
        #expect(try Data(contentsOf: url) == Data("report".utf8))
    }

    @Test func shortcutDiagnosticsDoNotStoreKeyOrModifiers() {
        let first = Shortcut(kind: .key, keyCode: 10, modifierFlags: [.control])
        let second = Shortcut(kind: .key, keyCode: 12, modifierFlags: [.command])
        #expect(first.diagnosticDescription == second.diagnosticDescription)
    }

    #if LOCAL_BUILD
    @Test func malformedOrLinkedCredentialStoreNeverBecomesAnEmptyStore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let domain = "VoiceInkCredentialTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let service = KeychainService(localDirectory: dir, defaults: defaults, domain: domain)
        #expect(service.save("fixture", forKey: "first"))
        let file = dir.appendingPathComponent("local-credentials.json")
        let damaged = Data("invalid".utf8)
        try damaged.write(to: file)
        #expect(!service.save("new", forKey: "second"))
        #expect(service.exists(forKey: "first") == nil)
        #expect(!service.delete(forKey: "first"))
        #expect(try Data(contentsOf: file) == damaged)
        let other = dir.appendingPathComponent("other")
        try FileManager.default.moveItem(at: file, to: other)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
        #expect(!service.save("new", forKey: "second"))
        #expect(try Data(contentsOf: other) == damaged)
        #expect(throws: (any Error).self) { _ = try service.backupItems() }
    }

    @Test func credentialsArePrivateFromCreationAndIgnoreRedirectedDirectories() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("real")
        let link = root.appendingPathComponent("alias")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = LocalCredentialFile(directory: folder)
        let content = ["fixture": Data("synthetic".utf8)]
        try file.write(content)
        #expect(try file.read() == content)
        let path = folder.appendingPathComponent("local-credentials.json")
        let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        let alias = LocalCredentialFile(directory: link)
        #expect(throws: (any Error).self) { _ = try alias.read() }
        #expect(throws: (any Error).self) { try alias.write([:]) }
        #expect(try file.read() == content)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["local-credentials.json"])
    }
    #endif

    @Test func confirmedCommandCollectsDiagnosticsWithoutSendingAnything() async {
        let result = await VoiceCommandExecutor.run(
            command: "printf 'ok'; printf 'details' >&2; exit 7", shell: .zsh, transcript: "local", timeout: 3
        )
        #expect(result.status == 7 && result.stdout == "ok" && result.stderr == "details")
        #expect(!result.succeeded && !result.timedOut)
    }
}
