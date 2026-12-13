import Darwin
import CryptoKit
import Foundation
import OSLog
import SQLite3
import SwiftData

/// The verified copy is private and disposable until the user confirms the preview.
final class FullBackupReview {
    let contents: FullBackupArchive.Contents
    let historyCount: Int
    let wordCount: Int
    let replacementCount: Int
    let credentialCount: Int
    let encrypted: Bool
    var preservesCredentials = false
    fileprivate let workspace: URL
    fileprivate var staged: URL { workspace.appendingPathComponent("prepared") }

    fileprivate init(_ contents: FullBackupArchive.Contents, counts: (history: Int, words: Int, replacements: Int),
                     credentials: Int, encrypted: Bool, workspace: URL) {
        self.contents = contents
        historyCount = counts.history
        wordCount = counts.words
        replacementCount = counts.replacements
        credentialCount = credentials
        self.encrypted = encrypted
        self.workspace = workspace
    }

    deinit { try? FileManager.default.removeItem(at: workspace) }
}

private struct PreparedFolders: Codable {
    let names: [String]
    let inventory: Data

    /// This receipt is local to this Mac. Files already passed archive CRC or
    /// authenticated decryption. Recheck their identity and kernel change times
    /// after the quit/reopen boundary without rereading gigabytes of model data.
    static func inventory(in directory: URL, names: [String]) throws -> Data {
        var hash = SHA256()
        func include(_ url: URL, relative: String, optional: Bool) throws {
            try Task.checkCancellation()
            hash.update(data: Data(relative.utf8) + [0])
            guard let file = try BackupFiles.info(url) else {
                guard optional else { throw FullBackupError.stagedDataChanged }
                hash.update(data: Data([0]))
                return
            }
            let kind = file.st_mode & S_IFMT
            guard kind == S_IFREG || kind == S_IFDIR else { throw FullBackupError.stagedDataChanged }
            let descriptor = "\(file.st_ino) \(file.st_mode) \(file.st_size) \(file.st_ctimespec.tv_sec) \(file.st_ctimespec.tv_nsec)"
            hash.update(data: Data(descriptor.utf8) + [0])
            if kind == S_IFDIR {
                let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    try include(child, relative: relative + "/" + child.lastPathComponent, optional: false)
                }
            }
        }
        for name in names.sorted() { try include(directory.appendingPathComponent(name), relative: name, optional: name != "app") }
        try include(directory.appendingPathComponent("state.plist"), relative: "state.plist", optional: false)
        return Data(hash.finalize())
    }
}

struct FullBackupRestore {
    let locations: FullBackupLocations
    let settings: FullBackupSettings
    private let fm = FileManager.default
    private var pending: URL { locations.restoreDirectory.appendingPathComponent(locations.pendingFolderName) }
    private var previous: URL { pending.appendingPathComponent("previous") }
    private var journal: URL { pending.appendingPathComponent("transaction.json") }
    private var committed: URL { pending.appendingPathComponent("committed") }
    var recoveryCredentialDirectory: URL? {
        fm.fileExists(atPath: journal.path) && !fm.fileExists(atPath: committed.path)
            ? previous.appendingPathComponent("app") : nil
    }
    var isPending: Bool { fm.fileExists(atPath: pending.path) }
    func hasPendingRestore() throws -> Bool { try BackupFiles.info(pending) != nil }
    var canDiscard: Bool { isPending && !fm.fileExists(atPath: journal.path) }

    func workspace() throws -> URL {
        let directory = locations.restoreDirectory.appendingPathComponent("work-" + UUID().uuidString)
        try FullBackupLocations.privateDirectory(directory)
        return directory
    }

    /// Runs off the UI thread while the live stores stay open. Publish only a fully
    /// extracted backup that this build can open, with recording URLs for this Mac.
    func review(_ file: URL, password: String, progress: Progress? = nil) throws -> FullBackupReview {
        guard !isPending else { throw FullBackupError.pendingRestore }
        let work = try workspace()
        var keepReview = false
        defer { if !keepReview { try? fm.removeItem(at: work) } }
        let archive: URL
        let encrypted = try BackupEncryption.isEncrypted(file)
        if encrypted {
            archive = work.appendingPathComponent("decrypted.zip")
            try BackupEncryption.current.decrypt(file, to: archive, password: password, progress: progress)
        } else {
            archive = file
        }
        let staged = work.appendingPathComponent("prepared")
        try FullBackupLocations.privateDirectory(staged)
        let contents = try FullBackupArchive(locations: locations).extract(archive, into: staged, progress: progress)
        if encrypted { try fm.removeItem(at: archive) }
        progress?.totalUnitCount = -1
        progress?.completedUnitCount = 0
        let counts = try validateStores(in: staged.appendingPathComponent("app"), preparing: true)
        let state = try FullBackupState.read(staged.appendingPathComponent("state.plist"))
        let receipt = try PreparedFolders(names: contents.folders, inventory: PreparedFolders.inventory(in: staged, names: contents.folders))
        try JSONEncoder().encode(receipt).write(to: staged.appendingPathComponent("folders.json"), options: .atomic)
        try Task.checkCancellation()
        keepReview = true
        let review = FullBackupReview(contents, counts: counts, credentials: state.credentials.count, encrypted: encrypted, workspace: work)
        review.preservesCredentials = state.keepExistingCredentials == true
        return review
    }

    func schedule(_ review: FullBackupReview) throws {
        guard !isPending else { throw FullBackupError.pendingRestore }
        guard review.workspace.deletingLastPathComponent().standardizedFileURL.path == locations.restoreDirectory.standardizedFileURL.path
        else { throw FullBackupError.invalidArchive }
        try fm.moveItem(at: review.staged, to: pending)
    }

    private func validateStores(in staged: URL, preparing: Bool) throws -> (history: Int, words: Int, replacements: Int) {
        // SwiftData may checkpoint WALs on a background queue after releasing
        // its container. Only open a disposable copy with SwiftData so the
        // reviewed files stay byte-for-byte stable until the next launch.
        let directory = try workspace()
        defer { try? fm.removeItem(at: directory) }
        let bytes = try FullBackupArchive.databases.reduce(Int64(0)) { try $0 + BackupFiles.size(staged.appendingPathComponent($1)) }
        try BackupFiles.requireSpace(bytes, at: directory)
        for name in FullBackupArchive.databases {
            let file = staged.appendingPathComponent(name)
            let working = directory.appendingPathComponent(name)
            if preparing {
                // A newly extracted archive has three standalone SQLite files.
                try fm.moveItem(at: file, to: working)
            } else {
                // Earlier versions could leave their already-rebased rows in a WAL.
                try SQLiteBackup.copy(file, to: working)
            }
        }
        for name in FullBackupArchive.databases {
            var db: OpaquePointer?
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement); sqlite3_close(db) }
            guard sqlite3_open_v2(directory.appendingPathComponent(name).path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
                sqlite3_prepare_v2(db, "PRAGMA quick_check", -1, &statement, nil) == SQLITE_OK,
                sqlite3_step(statement) == SQLITE_ROW, let result = sqlite3_column_text(statement, 0)
            else {
                throw NSError(domain: "SQLite", code: Int(sqlite3_errcode(db)), userInfo: [
                    NSLocalizedDescriptionKey: name + " — " + String(cString: sqlite3_errmsg(db))
                ])
            }
            let detail = String(cString: result)
            guard detail == "ok", sqlite3_step(statement) == SQLITE_DONE else {
                throw NSError(domain: "SQLite", code: Int(SQLITE_CORRUPT), userInfo: [NSLocalizedDescriptionKey: name + " — " + detail])
            }
        }
        let counts = try autoreleasepool {
            let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "FullBackupRestore")
            let container = try VoiceInkApp.createPersistentContainer(schema: VoiceInkApp.storageSchema, logger: logger, at: directory)
            let context = ModelContext(container)
            let words = try context.fetchCount(FetchDescriptor<VocabularyWord>())
            let replacements = try context.fetchCount(FetchDescriptor<WordReplacement>())
            _ = try context.fetchCount(FetchDescriptor<SessionMetric>())
            let recordings = locations.appData.appendingPathComponent("Recordings")
            var updated = 0
            var history = 0
            try context.enumerate(FetchDescriptor<Transcription>(), batchSize: 256, allowEscapingMutations: true) { item in
                try Task.checkCancellation()
                history += 1
                guard let reference = item.audioFileURL else { return }
                var rebased: String?
                if let old = URL(string: reference), old.isFileURL,
                   old.deletingLastPathComponent().lastPathComponent == "Recordings",
                   ![".", "..", ""].contains(old.lastPathComponent), !old.lastPathComponent.contains("/") {
                    rebased = recordings.appendingPathComponent(old.lastPathComponent).absoluteString
                }
                guard reference != rebased else { return }
                item.audioFileURL = rebased
                updated += 1
                if updated.isMultiple(of: 256) { try context.save() }
            }
            try context.save()
            return (history, words, replacements)
        }
        if preparing {
            for name in FullBackupArchive.databases {
                let file = staged.appendingPathComponent(name)
                try SQLiteBackup.copy(directory.appendingPathComponent(name), to: file)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
        }
        return counts
    }

    private func retire() throws {
        // A crash during recursive removal must never expose a half-deleted transaction on next launch.
        let retired = locations.restoreDirectory.appendingPathComponent("retired-" + UUID().uuidString)
        try fm.moveItem(at: pending, to: retired)
        try? fm.removeItem(at: retired)
    }

    func discardPrepared() throws {
        guard canDiscard else { throw FullBackupError.pendingRestore }
        try retire()
    }

    enum Outcome { case none, restored, rolledBack }

    /// Called with an exclusive lock before any live ModelContainer or app services are initialized.
    func applyAtLaunch() throws -> Outcome {
        guard isPending else { return .none }
        if fm.fileExists(atPath: committed.path) { try retire(); return .restored }
        let folders = locations.folders
        let encoded = try Data(contentsOf: pending.appendingPathComponent("folders.json"))
        let receipt = try? JSONDecoder().decode(PreparedFolders.self, from: encoded)
        let names = try receipt?.names ?? JSONDecoder().decode([String].self, from: encoded)
        guard Set(names).count == names.count, names.contains("app"), Set(names).isSubset(of: Set(folders.keys)) else {
            throw FullBackupError.invalidArchive
        }
        if fm.fileExists(atPath: journal.path) {
            try rollBack(names, folders: folders)
            return .rolledBack
        }

        if let receipt {
            guard try PreparedFolders.inventory(in: pending, names: names) == receipt.inventory else {
                throw FullBackupError.stagedDataChanged
            }
        } else {
            // A previous version may already have prepared a restore at upgrade time.
            // Verify all three required stores before touching the current installation.
            _ = try validateStores(in: pending.appendingPathComponent("app"), preparing: false)
        }
        let incoming = try FullBackupState.read(pending.appendingPathComponent("state.plist"))
        try FullBackupLocations.privateDirectory(previous)
        let local = try settings.capture()
        try local.write(to: previous.appendingPathComponent("state.plist"))
        let existed = try names.filter { try BackupFiles.info(folders[$0]!) != nil }
        try JSONEncoder().encode(existed).write(to: journal, options: .atomic)
        do {
            for name in names {
                let target = folders[name]!
                let staged = pending.appendingPathComponent(name)
                if existed.contains(name) {
                    try fm.moveItem(at: target, to: previous.appendingPathComponent(name))
                }
                if fm.fileExists(atPath: staged.path) {
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: staged, to: target)
                }
            }
            try settings.replace(incoming.applyingCredentials(from: local))
            try Data().write(to: committed, options: .atomic)
        } catch {
            try rollBack(names, folders: folders)
            throw error
        }
        try retire()
        return .restored
    }

    private func rollBack(_ names: [String], folders: [String: URL]) throws {
        let existed = try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: journal))
        let state = try FullBackupState.read(previous.appendingPathComponent("state.plist"))
        for name in names.reversed() {
            let target = folders[name]!
            let saved = previous.appendingPathComponent(name)
            if fm.fileExists(atPath: saved.path) {
                if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                try fm.moveItem(at: saved, to: target)
            } else if !existed.contains(name), fm.fileExists(atPath: target.path) {
                try fm.removeItem(at: target)
            }
        }
        try settings.replace(state)
        try retire()
    }

    /// New builds hold a shared lock for their lifetime. Crashes release it automatically.
    /// Only a solitary process may clean scratch files or install a prepared backup.
    func lockForLaunch() throws -> (FileHandle?, Bool) {
        let fd: Int32
        do {
            try FullBackupLocations.privateDirectory(locations.restoreDirectory)
            let path = locations.restoreDirectory.appendingPathComponent("session.lock").path
            fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            // The app can normally fall back to in-memory storage. An unavailable
            // backup folder must not prevent that launch when there is no transaction.
            guard try !hasPendingRestore() else { throw error }
            return (nil, false)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            let files = (try? fm.contentsOfDirectory(at: locations.restoreDirectory, includingPropertiesForKeys: nil)) ?? []
            for item in files where item.lastPathComponent.hasPrefix("work-") || item.lastPathComponent.hasPrefix("retired-") {
                try? fm.removeItem(at: item)
            }
            return (handle, true)
        }
        guard flock(fd, LOCK_SH | LOCK_NB) == 0, try !hasPendingRestore() else {
            throw NSError(domain: "VoiceInkBackup", code: 1, userInfo: [
                NSLocalizedDescriptionKey: backupText("Quit the other copy of VoiceInk, then reopen this one to restore.")
            ])
        }
        return (handle, false)
    }
}
