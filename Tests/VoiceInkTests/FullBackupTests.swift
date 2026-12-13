import Foundation
import OSLog
import os
import SwiftData
import Testing
@testable import VoiceInk

struct FullBackupTests {
    private final class Resources {}
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let device: FullBackupLocations
        let oldDevice: FullBackupLocations
        let original: FullBackupState
        let saved: FullBackupState
        let recording = "语音 1.wav"
        var state: FullBackupState
        var failNextReplace = false
        var store: FullBackupRestore {
            FullBackupRestore(locations: device, settings: FullBackupSettings(capture: { self.state }, replace: {
                self.state = $0
                if self.failNextReplace { self.failNextReplace = false; throw CocoaError(.fileWriteUnknown) }
            }))
        }

        init() throws {
            func locations(_ base: URL) -> FullBackupLocations {
                FullBackupLocations(appData: base.appendingPathComponent("data"),
                                    otherFolders: ["sounds": base.appendingPathComponent("sound-files"), "fluid-v3": base.appendingPathComponent("models")],
                                    restoreDirectory: base.appendingPathComponent("restore"))
            }
            device = locations(root.appendingPathComponent("new-mac"))
            oldDevice = locations(root.appendingPathComponent("old-mac"))
            original = try FullBackupState(preferences: PropertyListSerialization.data(fromPropertyList: ["mode": "current"], format: .binary, options: 0),
                                           credentials: ["other": Data("current".utf8)])
            saved = try FullBackupState(preferences: PropertyListSerialization.data(fromPropertyList: ["mode": "流式", "shortcut": [4, 6]], format: .binary, options: 0),
                                        credentials: ["Doubao": Data("file-fixture".utf8), "DoubaoStreaming": Data("stream-fixture".utf8)])
            state = original
            try FullBackupLocations.privateDirectory(root)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func put(_ value: String, at url: URL) throws {
            try FullBackupLocations.privateDirectory(url.deletingLastPathComponent())
            try Data(value.utf8).write(to: url)
        }

        func container(at location: URL) throws -> ModelContainer {
            try VoiceInkApp.createPersistentContainer(schema: VoiceInkApp.storageSchema, logger: Logger(), at: location)
        }

        func prepare(_ file: URL, password: String = "") throws {
            try store.schedule(store.review(file, password: password))
        }

        func archive() throws -> URL {
            let workspace = root.appendingPathComponent("capture")
            try FullBackupLocations.privateDirectory(workspace)
            let file = root.appendingPathComponent("backup.zip")
            let db = try container(at: oldDevice.appData)
            let context = ModelContext(db)
            let audio = oldDevice.appData.appendingPathComponent("Recordings").appendingPathComponent(recording)
            try put("audio bytes", at: audio)
            let row = Transcription(text: "测试转写", duration: 2, audioFileURL: audio.absoluteString)
            context.insert(row)
            context.insert(VocabularyWord(word: "豆包"))
            context.insert(WordReplacement(originalText: "vi", replacementText: "VoiceInk"))
            context.insert(SessionMetric(transcriptionId: row.id, wordCount: 2, audioDuration: 2, transcriptionModelName: "Seed",
                                         transcriptionDuration: nil, speedFactor: nil, modeName: nil, aiEnhancementModelName: nil, enhancementDuration: nil))
            try context.save()
            try put("whisper", at: oldDevice.appData.appendingPathComponent("WhisperModels/model.bin"))
            try put("fluid", at: oldDevice.otherFolders["fluid-v3"]!.appendingPathComponent("模型/weights"))
            try put("chime", at: oldDevice.otherFolders["sounds"]!.appendingPathComponent("chime.wav"))
            try put("portable items must come from the credential service", at: oldDevice.appData.appendingPathComponent("local-credentials.json"))
            try put("old state", at: device.appData.appendingPathComponent("original"))
            // Keep the live stores open so committed, uncheckpointed WAL records are tested.
            try withExtendedLifetime(db) { try FullBackupArchive(locations: oldDevice).write(to: file, scratch: workspace, state: saved) }
            return file
        }
    }

    @Test func completeMigrationThroughWebDAV() async throws {
        let f = try Fixture()
        let zip = try f.archive()
        let pass = "跨设备🔑\u{0} passphrase"
        let sealed = f.root.appendingPathComponent("backup.vibak")
        try BackupEncryption.current.encrypt(zip, to: sealed, password: pass)
        let server = try await TestWebDAV.start(in: f.root)
        defer { server.stop() }
        let dav = try WebDAVBackupClient(address: server.address, username: "test", password: "fixture")
        defer { dav.close() }
        let plainName = WebDAVBackupClient.name(encrypted: false)
        let encryptedName = WebDAVBackupClient.name(encrypted: true)
        try await dav.upload(zip, name: plainName)
        try await dav.upload(sealed, name: encryptedName)
        try await dav.testConnection()
        let listed = try await dav.list()
        #expect(Set(listed.map(\.name)) == Set([plainName, encryptedName]))
        #expect(listed.allSatisfy { $0.date != nil && ($0.size ?? 0) > 0 })
        // Uploads have create-only semantics, even when the caller retries the same name.
        await #expect(throws: FullBackupError.self) { try await dav.upload(zip, name: plainName) }
        let unauthorized = try WebDAVBackupClient(address: server.address, username: "test", password: "incorrect")
        defer { unauthorized.close() }
        await #expect(throws: FullBackupError.self) { try await unauthorized.list() }
        let plainCopy = f.root.appendingPathComponent("plain-copy")
        try await dav.download(plainName, to: plainCopy)
        #expect(try Data(contentsOf: plainCopy) == Data(contentsOf: zip))
        let incoming = f.root.appendingPathComponent("download")
        try await dav.download(encryptedName, to: incoming)
        #expect(try Data(contentsOf: incoming) == Data(contentsOf: sealed))
        #expect(throws: FullBackupError.self) { try f.store.review(incoming, password: "wrong") }
        #expect(!f.store.isPending)
        let verified = try f.store.review(incoming, password: pass)
        #expect(!f.store.isPending)
        #expect(verified.encrypted && verified.historyCount == 1 && verified.contents.recordings == 1)
        #expect(verified.wordCount == 1 && verified.replacementCount == 1 && verified.credentialCount == 2)
        #expect(verified.contents.createdAt != nil && verified.contents.bytes > 0)
        try f.store.schedule(verified)
        #expect(FileManager.default.fileExists(atPath: f.device.appData.appendingPathComponent("original").path))
        #expect(throws: FullBackupError.self) { try f.store.review(zip, password: "") }
        #expect(try f.store.applyAtLaunch() == .restored)
        #expect(!f.store.isPending)
        #expect(try f.store.applyAtLaunch() == .none)
        #expect(f.state.credentials == f.saved.credentials)
        #expect(try f.state.decodedPreferences()["mode"] as? String == "流式")
        #expect(try f.state.decodedPreferences()["shortcut"] as? [Int] == [4, 6])
        let context = try ModelContext(f.container(at: f.device.appData))
        let transcript = try #require(context.fetch(FetchDescriptor<Transcription>()).first)
        #expect(transcript.text == "测试转写")
        let restoredAudio = f.device.appData.appendingPathComponent("Recordings").appendingPathComponent(f.recording)
        #expect(transcript.audioFileURL == restoredAudio.absoluteString)
        #expect(try String(contentsOf: restoredAudio, encoding: .utf8) == "audio bytes")
        #expect(try context.fetch(FetchDescriptor<VocabularyWord>()).first?.word == "豆包")
        #expect(try context.fetch(FetchDescriptor<WordReplacement>()).first?.replacementText == "VoiceInk")
        #expect(try context.fetch(FetchDescriptor<SessionMetric>()).first?.transcriptionId == transcript.id)
        #expect(try String(contentsOf: f.device.otherFolders["sounds"]!.appendingPathComponent("chime.wav"), encoding: .utf8) == "chime")
        #expect(try String(contentsOf: f.device.otherFolders["fluid-v3"]!.appendingPathComponent("模型/weights"), encoding: .utf8) == "fluid")
        #expect(try String(contentsOf: f.device.appData.appendingPathComponent("WhisperModels/model.bin"), encoding: .utf8) == "whisper")
        #expect(!FileManager.default.fileExists(atPath: f.device.appData.appendingPathComponent("local-credentials.json").path))
        #expect(!FileManager.default.fileExists(atPath: f.device.appData.appendingPathComponent("original").path))
    }

    @Test func failedAndInterruptedRestoresPreserveOriginalData() throws {
        let f = try Fixture()
        let archive = try f.archive()
        try f.prepare(archive)
        try f.store.discardPrepared()
        #expect(!f.store.isPending)
        try f.prepare(archive)
        f.failNextReplace = true
        #expect(throws: CocoaError.self) { try f.store.applyAtLaunch() }
        #expect(!f.store.isPending)
        #expect(f.state.credentials == f.original.credentials)
        #expect(!FileManager.default.fileExists(atPath: f.device.otherFolders["fluid-v3"]!.path))
        #expect(try String(contentsOf: f.device.appData.appendingPathComponent("original"), encoding: .utf8) == "old state")

        try f.prepare(archive)
        let pending = f.device.restoreDirectory.appendingPathComponent("pending")
        let previous = pending.appendingPathComponent("previous")
        try FullBackupLocations.privateDirectory(previous)
        try f.original.write(to: previous.appendingPathComponent("state.plist"))
        try JSONEncoder().encode(["app"]).write(to: pending.appendingPathComponent("transaction.json"))
        try FileManager.default.moveItem(at: f.device.appData, to: previous.appendingPathComponent("app"))
        try FileManager.default.moveItem(at: pending.appendingPathComponent("app"), to: f.device.appData)
        #expect(try f.store.applyAtLaunch() == .rolledBack)
        #expect(try String(contentsOf: f.device.appData.appendingPathComponent("original"), encoding: .utf8) == "old state")
        #expect(!f.store.isPending)
    }

    @Test func encryptedFramesAuthenticateEveryChunkAndTheEnd() throws {
        let f = try Fixture()
        let input = f.root.appendingPathComponent("input")
        let plain = Data(repeating: 0xD8, count: (2 << 20) + 1)
        try plain.write(to: input)
        let cipher = BackupEncryption.current
        let a = f.root.appendingPathComponent("a")
        let b = f.root.appendingPathComponent("b")
        let output = f.root.appendingPathComponent("plain")
        try cipher.encrypt(input, to: a, password: "密码")
        try cipher.encrypt(input, to: b, password: "密码")
        let bytes = try Data(contentsOf: a)
        #expect(try bytes != Data(contentsOf: b))
        try cipher.decrypt(a, to: output, password: "密码")
        #expect(try Data(contentsOf: output) == plain)
        try FileManager.default.removeItem(at: output)
        var modified = bytes
        modified[1 << 20] ^= 1
        var unknownSuite = bytes
        unknownSuite["VoiceInkEnc".utf8.count + 1] = 250
        for damaged in [Data(bytes.dropLast()), bytes + [0], modified, unknownSuite] {
            try damaged.write(to: b)
            #expect(throws: FullBackupError.self) { try cipher.decrypt(b, to: output, password: "密码") }
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }
    }

    @Test func damagedPlainArchiveLeavesLiveDataAlone() throws {
        let f = try Fixture()
        let archive = try f.archive()
        var data = try Data(contentsOf: archive)
        // Flip a byte in the actual compressed payload. ditto stores a second
        // CRC in a trailing data descriptor, independent of the directory CRC.
        let name = try #require(data.range(of: Data(("app/Recordings/" + f.recording).utf8)))
        let header = name.lowerBound - 30
        guard header >= 0, data[header..<(header + 4)] == Data([0x50, 0x4b, 0x03, 0x04]) else {
            Issue.record("Missing local file header")
            return
        }
        let extra = Int(data[header + 28]) + 256 * Int(data[header + 29])
        data[name.upperBound + extra + 1] ^= 1
        try data.write(to: archive)
        #expect(throws: FullBackupError.self) { try f.store.review(archive, password: "") }
        #expect(!f.store.isPending)
        #expect(try String(contentsOf: f.device.appData.appendingPathComponent("original"), encoding: .utf8) == "old state")
    }

    @Test @MainActor func localExportAndPreviewCanBeCanceledWithoutAnAccount() async throws {
        let f = try Fixture()
        _ = try f.archive()
        let source = FullBackupRestore(locations: f.oldDevice, settings: FullBackupSettings(capture: { f.saved }, replace: { _ in }))
        let exporter = FullBackupPanelModel(restore: source)
        let receiver = FullBackupPanelModel(restore: f.store)
        for encrypted in [false, true] {
            let url = f.root.appendingPathComponent(encrypted ? "local.vibak" : "local.zip")
            try f.put("existing destination", at: url)
            var savedContext = false
            let pass = encrypted ? "本地测试口令" : nil
            try await exporter.create(.local(url), password: pass, saveChanges: { savedContext = true })
            #expect(savedContext && exporter.saved == nil)
            #expect(try BackupEncryption.isEncrypted(url) == encrypted)
            try await receiver.inspect(.local(url), password: pass ?? "")
            #expect(receiver.review?.historyCount == 1 && !receiver.pending && !f.store.isPending)
            receiver.clearReview()
            #expect(receiver.review == nil && !f.store.isPending)
            #expect(try String(contentsOf: f.device.appData.appendingPathComponent("original"), encoding: .utf8) == "old state")
        }
        let original = f.root.appendingPathComponent("existing.zip")
        try f.put("keep", at: original)
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            try BackupFiles.export(f.root.appendingPathComponent("local.zip"), to: original)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try String(contentsOf: original, encoding: .utf8) == "keep")
    }

    @Test @MainActor func plainNativeArchiveOmitsKeysAndPreservesDestinationCredentials() async throws {
        let f = try Fixture()
        _ = try f.archive()
        let source = FullBackupRestore(locations: f.oldDevice, settings: .init(capture: { f.saved }, replace: { _ in }))
        let archive = f.root.appendingPathComponent("portable.zip")
        let model = FullBackupPanelModel(restore: source)
        try await model.create(.local(archive), password: nil, saveChanges: {})
        let review = try f.store.review(archive, password: "")
        #expect(review.preservesCredentials && review.credentialCount == 0)
        try f.store.schedule(review)
        _ = try f.store.applyAtLaunch()
        #expect(f.state.credentials == f.original.credentials)
        #expect(f.state.preferences == f.saved.preferences)
    }

    @Test func localBackupCannotGrowInsideItsOwnDataOrStaging() throws {
        let f = try Fixture()
        _ = try f.archive()
        let work = try f.store.workspace()
        let alias = f.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: f.device.appData)
        for parent in [alias, work, f.device.appData, f.oldDevice.appData.appendingPathComponent("Recordings")] {
            let locations = parent.lastPathComponent == "Recordings" ? f.oldDevice : f.device
            #expect(throws: FullBackupError.self) {
                try locations.validateExportDestination(parent.appendingPathComponent("copy.zip"))
            }
        }
        try f.device.validateExportDestination(f.root.appendingPathComponent("copy.zip"))
    }

    @Test func unavailableLaunchLockOnlyAllowsOpeningWithoutAPendingRestore() throws {
        let f = try Fixture()
        let path = f.device.restoreDirectory
        try FullBackupLocations.privateDirectory(path.appendingPathComponent("session.lock"))
        let (handle, exclusive) = try f.store.lockForLaunch()
        #expect(handle == nil && !exclusive)
        try FullBackupLocations.privateDirectory(path.appendingPathComponent(f.device.pendingFolderName))
        #expect(throws: POSIXError.self) { try f.store.lockForLaunch() }
        #expect(try f.store.hasPendingRestore())
    }

    @Test @MainActor func droppedConnectionKeepsEncryptedUploadAcrossReopen() async throws {
        let f = try Fixture()
        _ = try f.archive()
        let server = try await TestWebDAV.start(in: f.root, fault: "offline")
        defer { server.stop() }
        let login = BackupServerLogin(address: server.address, username: "test", password: "fixture")
        let store = FullBackupRestore(locations: f.oldDevice, settings: FullBackupSettings(capture: { f.saved }, replace: { _ in }))
        let first = FullBackupPanelModel(restore: store)
        let pass = "独立备份密码"
        await #expect(throws: URLError.self) {
            try await first.create(.webDAV(login), password: pass, saveChanges: {})
        }
        let before = try #require(first.saved)
        let reopened = FullBackupPanelModel(restore: store)
        reopened.load()
        #expect(reopened.saved == before)
        let exported = f.root.appendingPathComponent("cached.vibak")
        try await reopened.exportSaved(before, to: exported)
        #expect(try BackupEncryption.isEncrypted(exported))
        try f.put("online", at: f.root.appendingPathComponent("recovered"))
        try await reopened.retry(before, password: "fixture")
        #expect(reopened.saved == nil)
        let dav = try login.connect()
        defer { dav.close() }
        #expect(try await dav.list().map(\.name) == [before.name])
        let remote = f.root.appendingPathComponent("uploaded")
        try await dav.download(before.name, to: remote)
        #expect(try Data(contentsOf: exported) == Data(contentsOf: remote))
        #expect(try f.store.review(remote, password: pass).credentialCount == 2)
    }

    @Test func existingRemoteFileIsComparedBeforeResolvingAnAmbiguousUpload() async throws {
        for fault in ["lost-ack", "collision"] {
            let f = try Fixture()
            let file = try f.archive()
            let server = try await TestWebDAV.start(in: f.root, fault: fault)
            defer { server.stop() }
            let client = try WebDAVBackupClient(address: server.address, username: "test", password: "fixture")
            defer { client.close() }
            let queue = WebDAVUploadStore(locations: f.device)
            let ticket = try queue.enqueue(file, name: WebDAVBackupClient.name(encrypted: false), for: client)
            let wrong = try WebDAVBackupClient(address: server.address, username: "another-user", password: "")
            defer { wrong.close() }
            await #expect(throws: FullBackupError.self) { try await queue.send(ticket, using: wrong) }
            await #expect(throws: FullBackupError.self) { try await queue.send(ticket, using: client) }
            #expect(try queue.current() == ticket)
            if fault == "lost-ack" {
                try await queue.send(ticket, using: client)
                #expect(try await client.list().map(\.name) == [ticket.name])
            } else {
                await #expect(throws: FullBackupError.self) { try await queue.send(ticket, using: client) }
                #expect(try queue.current() == ticket)
                let renamed = try queue.newName(for: ticket)
                #expect(renamed.name != ticket.name)
                try await queue.send(renamed, using: client)
                #expect(try await Set(client.list().map(\.name)) == Set([renamed.name, ticket.name]))
            }
            #expect(try queue.current() == nil)
        }
    }

    @Test func changedOrMissingPreparedDataNeverReplacesTheLiveStores() throws {
        let f = try Fixture()
        let zip = try f.archive()
        let staged = f.device.restoreDirectory.appendingPathComponent("pending")
        for relative in ["app/Recordings/" + f.recording, "sounds", "app"] {
            try f.prepare(zip)
            let changed = staged.appendingPathComponent(relative)
            if relative.hasSuffix(".wav") {
                try Data("other data!".utf8).write(to: changed) // same length
            } else {
                try FileManager.default.removeItem(at: changed)
            }
            #expect(throws: FullBackupError.self) { try f.store.applyAtLaunch() }
            #expect(f.store.canDiscard && f.state.credentials == f.original.credentials)
            #expect(try String(contentsOf: f.device.appData.appendingPathComponent("original"), encoding: .utf8) == "old state")
            try f.store.discardPrepared()
        }
        // Existing installations can have an unconsumed array-format staging receipt.
        try f.prepare(zip)
        try JSONEncoder().encode(f.device.folders.keys.sorted()).write(to: staged.appendingPathComponent("folders.json"))
        #expect(try f.store.applyAtLaunch() == .restored)
    }

    @Test func restoresEncryptedBackupWrittenByThePreviousRelease() throws {
        // Produced by the unmodified archive writer, cipher and SwiftData models
        // from the pre-iteration checkpoint. All its contents are synthetic.
        let f = try Fixture()
        let fixture = try #require(Bundle(for: Resources.self).url(forResource: "FullBackupBeforeIteration", withExtension: "vibak"))
        let review = try f.store.review(fixture, password: "fixture-passphrase")
        #expect(review.encrypted && review.contents.createdAt == nil && review.contents.appVersion == nil)
        #expect(review.historyCount == 1 && review.contents.recordings == 1 && review.wordCount == 1)
        try f.store.schedule(review)
        #expect(try f.store.applyAtLaunch() == .restored)
        let context = try ModelContext(f.container(at: f.device.appData))
        let row = try #require(context.fetch(FetchDescriptor<Transcription>()).first)
        #expect(row.text == "旧版测试转写")
        let audio = f.device.appData.appendingPathComponent("Recordings/old.wav")
        #expect(row.audioFileURL == audio.absoluteString)
        #expect(try String(contentsOf: audio, encoding: .utf8) == "synthetic audio")
        #expect(f.state.credentials == f.saved.credentials)
    }

    @Test func largeTransfersReportBytesBeforeCompletion() async throws {
        let f = try Fixture()
        let server = try await TestWebDAV.start(in: f.root, fault: "slow")
        defer { server.stop() }
        let data = Data(repeating: 0x76, count: 12 << 20)
        let file = f.root.appendingPathComponent("large")
        try data.write(to: file)
        let name = WebDAVBackupClient.name(encrypted: false)
        for uploading in [true, false] {
            let meter = Progress(totalUnitCount: -1)
            let sawIntermediate = OSAllocatedUnfairLock(initialState: false)
            let observation = meter.observe(\.completedUnitCount, options: [.new]) { _, change in
                if let bytes = change.newValue, bytes > 0 && bytes < data.count {
                    sawIntermediate.withLock { $0 = true }
                }
            }
            defer { observation.invalidate() }
            let dav = try WebDAVBackupClient(address: server.address, username: "test", password: "fixture", progress: meter)
            defer { dav.close() }
            if uploading { try await dav.upload(file, name: name) }
            else { try await dav.download(name, to: f.root.appendingPathComponent("large-copy")) }
            #expect(sawIntermediate.withLock { $0 }, "Expected live progress during \(uploading ? "upload" : "download")")
            #expect(meter.completedUnitCount == data.count && meter.totalUnitCount == data.count)
        }
    }

    #if LOCAL_BUILD
    @Test func localAndLegacyCredentialsArePortableAndReplacedExactly() throws {
        let f = try Fixture()
        let domain = "VoiceInkBackupTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let service = KeychainService(localDirectory: f.device.appData, defaults: defaults, domain: domain)
        let route = DoubaoRecognitionRoute.streaming.credentialProvider
        defaults.set(Data("stream-test".utf8), forKey: "LocalKeychain_" + route)
        #expect(service.save("file-test", forKey: "doubao"))
        let storage = FullBackupSettings.stored(in: defaults, domain: domain, keychain: service, loginEnabled: { true })
        defaults.set("file", forKey: "route")
        defaults.register(defaults: ["outsidePersistentDomain": 1])
        let snapshot = try storage.capture()
        #expect(snapshot.launchAtLogin == true)
        let prefs = try snapshot.decodedPreferences()
        #expect(prefs["route"] as? String == "file")
        #expect(prefs["outsidePersistentDomain"] == nil)
        #expect(prefs["LocalKeychain_" + route] == nil)
        let items = snapshot.credentials
        #expect(items == ["doubao": Data("file-test".utf8), route: Data("stream-test".utf8)])
        let replacement = ["custom-provider": Data([0, 128, 255])]
        try storage.replace(FullBackupState(preferences: f.saved.preferences, credentials: replacement, launchAtLogin: false))
        #expect(try service.backupItems() == replacement)
        #expect(service.getData(forKey: route) == nil)
        #expect(defaults.data(forKey: "LocalKeychain_" + route) == nil)
        #expect(defaults.string(forKey: "route") == nil)
        #expect(defaults.string(forKey: "mode") == "流式")
        #expect(defaults.object(forKey: FullBackupSettings.restoredLoginPreference) as? Bool == false)
        let file = f.device.appData.appendingPathComponent("local-credentials.json")
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        try Data("damaged".utf8).write(to: file)
        #expect(throws: DecodingError.self) { try service.backupItems() }
    }
    #endif
}

/// Small loopback DAV collection for real URLSession upload/download tasks. Xcode's
/// Python is used only by tests, and no user credentials or external servers are used.
private struct TestWebDAV {
    private let process: Process
    private let exited: DispatchSemaphore
    let address: String

    // waitUntilExit can stall on a cooperative worker even after the child is gone.
    // Install the handler before launch and bound cleanup, including failed starts.
    func stop() {
        if process.isRunning { process.terminate() }
        if exited.wait(timeout: .now() + 5) == .timedOut {
            Issue.record("Local WebDAV test server did not exit in time")
        }
    }

    static func start(in directory: URL, fault: String = "none") async throws -> Self {
        let endpoint = directory.appendingPathComponent("port")
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-I", "-u", "-c", #"""
import base64, http.server, pathlib, socket, sys, time
files = {}
class DAV(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def reply(self, code, body=b''):
        self.send_response(code)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        if body and self.command == 'GET' and sys.argv[2] == 'slow':
            for offset in range(0, len(body), 64*1024):
                self.wfile.write(body[offset:offset+64*1024])
                time.sleep(.004)
        else: self.wfile.write(body)
    def auth(self):
        if self.headers.get('Authorization') == 'Basic ' + base64.b64encode(b'test:fixture').decode(): return True
        self.reply(401)
        return False
    def do_PUT(self):
        size = int(self.headers['Content-Length'])
        if sys.argv[2] == 'slow':
            chunks = []
            for offset in range(0, size, 64*1024):
                chunks.append(self.rfile.read(min(64*1024, size-offset)))
                time.sleep(.004)
            body = b''.join(chunks)
        else: body = self.rfile.read(size)
        if not self.auth(): return
        if self.headers.get('If-None-Match') != '*': return self.reply(400)
        if sys.argv[2] == 'offline' and not pathlib.Path(sys.argv[3]).exists():
            self.connection.shutdown(socket.SHUT_RDWR)
            self.close_connection = True
            return
        if self.path in files: return self.reply(412)
        if not files and sys.argv[2] in ('lost-ack', 'collision'):
            files[self.path] = body if sys.argv[2] == 'lost-ack' else bytes([body[0] ^ 1]) + body[1:]
            return self.reply(503)
        files[self.path] = body
        self.reply(201)
    def do_GET(self):
        if self.auth(): self.reply(200, files[self.path]) if self.path in files else self.reply(404)
    def do_PROPFIND(self):
        self.rfile.read(int(self.headers.get('Content-Length', 0)))
        if not self.auth(): return
        if self.headers.get('Depth') not in ('0', '1') or not self.path.endswith('/'): return self.reply(400)
        def entry(k):
            kind = '<d:resourcetype><d:collection/></d:resourcetype>' if k == self.path else '<d:resourcetype/>'
            size = '<d:getcontentlength>'+str(len(files.get(k, b'')))+'</d:getcontentlength>'
            return '<d:response><d:href>'+k+'</d:href><d:propstat><d:prop>'+kind+size+'</d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>'
        items = [self.path]
        if self.headers.get('Depth') == '1':
            items += list(files) + [self.path+'unrelated.txt', '/elsewhere/VoiceInk-outside.zip', 'https://example.invalid/VoiceInk-wrong.zip']
        self.reply(207, ('<d:multistatus xmlns:d="DAV:">'+''.join(map(entry, items))+'</d:multistatus>').encode())
httpd = http.server.HTTPServer(('127.0.0.1', 0), DAV)
pathlib.Path(sys.argv[1]).write_text(str(httpd.server_port))
httpd.serve_forever()
"""#, endpoint.path, fault, directory.appendingPathComponent("recovered").path]
        let exited = DispatchSemaphore(value: 0)
        server.terminationHandler = { _ in exited.signal() }
        try server.run()
        do {
            for _ in 0..<150 {
                if let raw = try? String(contentsOf: endpoint, encoding: .utf8), let port = Int(raw) {
                    return Self(process: server, exited: exited, address: "http://127.0.0.1:\(port)/备份")
                }
                guard server.isRunning else { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            throw URLError(.cannotConnectToHost)
        } catch {
            Self(process: server, exited: exited, address: "").stop()
            throw error
        }
    }
}
