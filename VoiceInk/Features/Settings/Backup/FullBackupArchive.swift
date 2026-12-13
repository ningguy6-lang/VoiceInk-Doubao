import Foundation
import SQLite3
import ServiceManagement
import ZIPFoundation

struct FullBackupLocations {
    let appData: URL
    let otherFolders: [String: URL]
    let restoreDirectory: URL
    var pendingFolderName = "pending"

    static var current: Self {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var other = ["sounds": support.appendingPathComponent("VoiceInk/CustomSounds")]
        for (id, url) in FluidAudioModelManager.backupModelDirectories { other["fluid-" + id] = url }
        return Self(appData: support.appendingPathComponent("com.prakashjoshipax.VoiceInk"),
                    otherFolders: other, restoreDirectory: support.appendingPathComponent("com.prakashjoshipax.VoiceInk.restore"),
                    pendingFolderName: Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true ? "pending-dev" : "pending")
    }

    var folders: [String: URL] { otherFolders.merging(["app": appData]) { _, app in app } }

    func validateExportDestination(_ url: URL) throws {
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        for directory in Array(folders.values) + [restoreDirectory] {
            guard try BackupFiles.info(directory) != nil else { continue }
            var relation = FileManager.URLRelationship.other
            try FileManager.default.getRelationship(&relation, ofDirectoryAt: directory.resolvingSymlinksInPath(), toItemAt: parent)
            guard relation == .other else { throw FullBackupError.exportInsideData }
        }
    }

    static func privateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}

struct FullBackupState: Codable {
    let preferences: Data
    let credentials: [String: Data]
    var launchAtLogin: Bool?
    var keepExistingCredentials: Bool?

    func withoutCredentials() -> Self {
        Self(preferences: preferences, credentials: [:], launchAtLogin: launchAtLogin, keepExistingCredentials: true)
    }

    func applyingCredentials(from local: Self) -> Self {
        guard keepExistingCredentials == true else { return self }
        return Self(preferences: preferences, credentials: local.credentials, launchAtLogin: launchAtLogin)
    }

    func decodedPreferences() throws -> [String: Any] {
        guard let values = try PropertyListSerialization.propertyList(from: preferences, format: nil) as? [String: Any],
              !values.keys.contains(where: { $0.hasPrefix("LocalKeychain_") })
        else { throw FullBackupError.invalidArchive }
        return values
    }

    func write(to url: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    static func read(_ url: URL) throws -> Self {
        let state = try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: url))
        _ = try state.decodedPreferences()
        return state
    }
}

struct FullBackupSettings {
    static let restoredLoginPreference = "fullBackupPendingLaunchAtLogin"
    let capture: () throws -> FullBackupState
    let replace: (FullBackupState) throws -> Void

    static var current: Self {
        stored(in: .standard, domain: Bundle.main.bundleIdentifier!, keychain: .shared) {
            let status = SMAppService.mainApp.status
            return status == .enabled || status == .requiresApproval
        }
    }

    static func stored(in defaults: UserDefaults, domain: String, keychain: KeychainService, loginEnabled: @escaping () -> Bool) -> Self {
        return Self {
            let preferences = (defaults.persistentDomain(forName: domain) ?? [:]).filter {
                !$0.key.hasPrefix("LocalKeychain_") && !$0.key.hasPrefix("VoiceInk.security.") && $0.key != restoredLoginPreference
            }
            return try FullBackupState(
                preferences: PropertyListSerialization.data(fromPropertyList: preferences, format: .binary, options: 0),
                credentials: keychain.backupItems(), launchAtLogin: loginEnabled())
        } replace: { state in
            var preferences = try state.decodedPreferences().filter { !$0.key.hasPrefix("VoiceInk.security.") }
            let local = defaults.persistentDomain(forName: domain) ?? [:]
            for (key, value) in local where key.hasPrefix("VoiceInk.security.") { preferences[key] = value }
            preferences[restoredLoginPreference] = state.launchAtLogin
            try keychain.replaceBackupItems(state.credentials)
            defaults.setPersistentDomain(preferences, forName: domain)
            guard defaults.synchronize() else { throw CocoaError(.fileWriteUnknown) }
        }
    }
}

private struct FullBackupManifest: Codable {
    let version: Int
    let capturedFolders: [String] // Includes known folders that did not exist at capture time.
    let entries: [String]
    var createdAt: Date?
    var appVersion: String?
}

struct FullBackupArchive {
    struct Contents {
        let folders: [String]
        let createdAt: Date?
        let appVersion: String?
        let recordings: Int
        let bytes: Int64
    }
    static let databases = ["default.store", "dictionary.store", "stats.store"]
    private static let bufferSize = 1 << 20
    private static let maxManifestBytes = 32 << 20
    private static let maxSettingsBytes = 128 << 20
    let locations: FullBackupLocations

    private static func excluded(_ path: String) -> Bool {
        let normalized = path.lowercased()
        if normalized == "app/local-credentials.json" || normalized.hasPrefix("app/.credentials-") { return true }
        return databases.contains { db in
            ["-wal", "-shm", "-journal"].contains { path == "app/" + db + $0 }
        }
    }

    private static func valid(component: String) -> Bool {
        !component.isEmpty && component != "." && component != ".." && !component.contains("\\")
            && !component.contains("/") && !component.contains("\0")
    }

    func write(to destination: URL, scratch directory: URL, state: FullBackupState, progress: Progress? = nil) throws {
        let fm = FileManager.default
        let scratch = directory.appendingPathComponent("snapshot-" + UUID().uuidString)
        try FullBackupLocations.privateDirectory(scratch)
        defer { try? fm.removeItem(at: scratch) }
        let folders = locations.folders
        struct Member {
            let file: URL
            let path: String
            let isDirectory: Bool
            let size: Int64
            let modified: Date?
        }
        var members: [Member] = []
        for db in Self.databases {
            let source = locations.appData.appendingPathComponent(db)
            guard try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                  source.resolvingSymlinksInPath().path == locations.appData.resolvingSymlinksInPath().appendingPathComponent(db).path
            else { throw FullBackupError.storageUnavailable }
            try SQLiteBackup.copy(source, to: scratch.appendingPathComponent(db))
        }

        func collect(_ url: URL, path: String, root: URL, ancestors: Set<String>) throws {
            try Task.checkCancellation()
            if Self.excluded(path) { return }
            let physical = url.resolvingSymlinksInPath().standardizedFileURL
            // A link to an excluded file must not reintroduce it under an alias.
            if Self.excluded(String(path.prefix(while: { $0 != "/" })) + physical.path.dropFirst(root.path.count)) { return }
            guard physical.path == root.path || physical.path.hasPrefix(root.path + "/"),
                  !ancestors.contains(physical.path) else { throw CocoaError(.fileReadInvalidFileName, userInfo: [NSFilePathErrorKey: url.path]) }
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            let info = try physical.resourceValues(forKeys: keys)
            if info.isDirectory == true {
                members.append(Member(file: physical, path: path + "/", isDirectory: true, size: 0, modified: nil))
                let children = try fm.contentsOfDirectory(at: physical, includingPropertiesForKeys: nil)
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    guard Self.valid(component: child.lastPathComponent) else { throw CocoaError(.fileReadInvalidFileName) }
                    try collect(child, path: path + "/" + child.lastPathComponent, root: root, ancestors: ancestors.union([physical.path]))
                }
            } else {
                guard info.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
                let db = Self.databases.first { path == "app/" + $0 }
                let file = db.map { scratch.appendingPathComponent($0) } ?? physical
                let modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                members.append(Member(file: file, path: path, isDirectory: false, size: try BackupFiles.size(file), modified: modified))
            }
        }
        for name in folders.keys.sorted() {
            guard let folder = folders[name], let info = try BackupFiles.info(folder) else { continue }
            guard info.st_mode & S_IFMT == S_IFDIR else {
                throw CocoaError(.fileReadInvalidFileName, userInfo: [NSFilePathErrorKey: folder.path])
            }
            try collect(folder, path: name, root: folder.resolvingSymlinksInPath().standardizedFileURL, ancestors: [])
        }
        let bytes = members.reduce(Int64(0)) { $0 + $1.size }
        try BackupFiles.requireSpace(bytes, at: directory)
        progress?.totalUnitCount = bytes
        progress?.completedUnitCount = 0
        // ditto only sees this allowlisted snapshot. APFS clones avoid copying
        // multi-GB recordings and models on the normal, same-volume path.
        let snapshot = scratch.appendingPathComponent("payload")
        try FullBackupLocations.privateDirectory(snapshot)
        for member in members {
            try Task.checkCancellation()
            let target = snapshot.appendingPathComponent(member.path)
            if member.isDirectory {
                try FullBackupLocations.privateDirectory(target)
            } else {
                if clonefile(member.file.path, target.path, 0) != 0 {
                    try fm.copyItem(at: member.file, to: target)
                }
                let after = try URL(fileURLWithPath: member.file.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                guard let info = try BackupFiles.info(target), (info.st_mode & S_IFMT) == S_IFREG,
                      try BackupFiles.size(target) == member.size, after.fileSize == Int(member.size),
                      after.contentModificationDate == member.modified else { throw FullBackupError.fileChanged }
            }
        }
        let stateFile = snapshot.appendingPathComponent("state.plist")
        try state.write(to: stateFile)
        guard let stateSize = try stateFile.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              stateSize <= Self.maxSettingsBytes else { throw CocoaError(.fileReadTooLarge) }
        let manifestFile = snapshot.appendingPathComponent("manifest.json")
        let manifest = FullBackupManifest(version: 1, capturedFolders: folders.keys.sorted(), entries: members.map(\.path) + ["state.plist"],
                                          createdAt: Date(), appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let manifestData = try JSONEncoder().encode(manifest)
        guard manifestData.count <= Self.maxManifestBytes else { throw CocoaError(.fileReadTooLarge) }
        try manifestData.write(to: manifestFile)
        progress?.totalUnitCount = -1
        let process = CommandProcess(
            executable: URL(fileURLWithPath: "/usr/bin/ditto"),
            arguments: ["-c", "-k", "--norsrc", "--noextattr", "--noacl", "--noqtn",
                        "--zlibCompressionLevel", "1", snapshot.path, destination.path],
            captureOutput: false, environment: { ShellCommandEnvironment.systemEnvironment() }
        )
        try Task.checkCancellation()
        guard try BackupFiles.info(destination) == nil else { throw CocoaError(.fileWriteFileExists) }
        do {
            _ = try process.runSynchronously(timeout: 4 * 60 * 60)
            try Task.checkCancellation()
            progress?.totalUnitCount = bytes
            progress?.completedUnitCount = bytes
        } catch {
            try? fm.removeItem(at: destination)
            if error is CancellationError { throw error }
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Only materialize regular files and directories in a new private staging directory.
    /// Bound the actual bytes written as well as the sizes advertised by the ZIP directory.
    func extract(_ source: URL, into staging: URL, progress: Progress? = nil) throws -> Contents {
        let archive = try Archive(url: source, accessMode: .read, pathEncoding: .utf8)
        guard let manifestEntry = archive["manifest.json"], manifestEntry.type == .file,
              manifestEntry.uncompressedSize <= Self.maxManifestBytes else { throw FullBackupError.invalidArchive }
        var data = Data()
        let crc = try archive.extract(manifestEntry) { chunk in
            guard data.count + chunk.count <= Self.maxManifestBytes else { throw FullBackupError.invalidArchive }
            data.append(chunk)
        }
        guard crc == manifestEntry.checksum else { throw FullBackupError.invalidArchive }
        let manifest = try JSONDecoder().decode(FullBackupManifest.self, from: data)
        guard manifest.version == 1 else { throw FullBackupError.unsupportedFormat }
        let folders = Set(manifest.capturedFolders)
        guard folders.contains("app"), folders.isSubset(of: Set(locations.folders.keys)),
              folders.count == manifest.capturedFolders.count else { throw FullBackupError.unsupportedFormat }
        let expected = Set(manifest.entries)
        let required = ["state.plist", "app/"] + Self.databases.map { "app/" + $0 }
        guard manifest.entries.count == expected.count, expected.isSuperset(of: required),
              !expected.contains("manifest.json") else { throw FullBackupError.invalidArchive }
        let archiveSize = UInt64(try BackupFiles.size(source))
        // Validate compressed totals independently from the on-disk space
        // needed to expand them. Each output is also bounded during extraction.
        var compressedBytes: UInt64 = 0
        var fileBytes: UInt64 = 0
        for entry in archive where entry.type == .file && entry.path(using: .utf8) != "manifest.json" {
            guard entry.compressedSize <= archiveSize - compressedBytes,
                  entry.uncompressedSize <= UInt64(Int64.max) - fileBytes,
                  entry.uncompressedSize / 1_100 <= entry.compressedSize else { throw FullBackupError.invalidArchive }
            compressedBytes += entry.compressedSize
            fileBytes += entry.uncompressedSize
        }
        try BackupFiles.requireSpace(Int64(fileBytes), at: staging)
        progress?.totalUnitCount = Int64(fileBytes)
        progress?.completedUnitCount = 0
        var remaining = fileBytes
        var recordings = 0
        var seen: Set<String> = []
        for entry in archive {
            try Task.checkCancellation()
            // ditto writes UTF-8 names without always setting the ZIP UTF-8 bit.
            let path = entry.path(using: .utf8)
            guard seen.insert(path).inserted else { throw FullBackupError.invalidArchive }
            if path == "manifest.json" { continue }
            let directory = entry.type == .directory
            let trimmed = directory && path.hasSuffix("/") ? String(path.dropLast()) : path
            let components = trimmed.components(separatedBy: "/")
            guard expected.contains(path), !Self.excluded(trimmed), directory || entry.type == .file,
                  path.hasSuffix("/") == directory, components.allSatisfy(Self.valid(component:)),
                  (components.count == 1 && path == "state.plist") || folders.contains(components[0]),
                  entry.uncompressedSize <= remaining,
                  components.count > 1 || path == "state.plist" || directory
            else { throw FullBackupError.invalidArchive }
            let target = staging.appendingPathComponent(trimmed)
            if components.count > 1 {
                let parent = components.dropLast().joined(separator: "/") + "/"
                guard seen.contains(parent) else { throw FullBackupError.invalidArchive }
            }
            // Also catches case and normalization aliases on the destination volume.
            guard !FileManager.default.fileExists(atPath: target.path) else { throw FullBackupError.invalidArchive }
            if directory {
                guard entry.uncompressedSize == 0 else { throw FullBackupError.invalidArchive }
                try FullBackupLocations.privateDirectory(target)
            } else {
                if path == "state.plist", entry.uncompressedSize > Self.maxSettingsBytes { throw FullBackupError.invalidArchive }
                remaining -= entry.uncompressedSize
                try Data().write(to: target, options: .withoutOverwriting)
                let output = try FileHandle(forWritingTo: target)
                var written: UInt64 = 0
                let checksum: UInt32
                do {
                    checksum = try archive.extract(entry, bufferSize: Self.bufferSize) { bytes in
                        try Task.checkCancellation()
                        written += UInt64(bytes.count)
                        guard written <= entry.uncompressedSize else { throw FullBackupError.invalidArchive }
                        try output.write(contentsOf: bytes)
                        progress?.completedUnitCount += Int64(bytes.count)
                    }
                    try output.close()
                } catch {
                    try? output.close()
                    throw error
                }
                guard written == entry.uncompressedSize, checksum == entry.checksum else { throw FullBackupError.invalidArchive }
                var attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o600 | ((entry.fileAttributes[.posixPermissions] as? Int ?? 0) & 0o100)]
                attrs[.modificationDate] = entry.fileAttributes[.modificationDate]
                try FileManager.default.setAttributes(attrs, ofItemAtPath: target.path)
                if path.hasPrefix("app/Recordings/"), target.pathExtension.lowercased() == "wav" { recordings += 1 }
            }
        }
        guard seen == expected.union(["manifest.json"]) else { throw FullBackupError.invalidArchive }
        _ = try FullBackupState.read(staging.appendingPathComponent("state.plist"))
        return Contents(folders: manifest.capturedFolders, createdAt: manifest.createdAt, appVersion: manifest.appVersion,
                        recordings: recordings, bytes: Int64(fileBytes))
    }
}

enum SQLiteBackup {
    static func copy(_ source: URL, to destination: URL) throws {
        var input: OpaquePointer?
        var output: OpaquePointer?
        defer { sqlite3_close(input); sqlite3_close(output) }
        guard sqlite3_open_v2(source.path, &input, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_open_v2(destination.path, &output, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let backup = sqlite3_backup_init(output, "main", input, "main")
        else { throw FullBackupError.storageUnavailable }
        var status: Int32 = SQLITE_OK
        let deadline = Date().addingTimeInterval(15)
        do {
            repeat {
                try Task.checkCancellation()
                status = sqlite3_backup_step(backup, 256)
                if status == SQLITE_BUSY || status == SQLITE_LOCKED {
                    guard Date() < deadline else { throw FullBackupError.fileChanged }
                    Thread.sleep(forTimeInterval: 0.025)
                }
            } while status == SQLITE_OK || status == SQLITE_BUSY || status == SQLITE_LOCKED
        } catch {
            sqlite3_backup_finish(backup)
            throw error
        }
        // The live Core Data store uses WAL. Make each exported main database
        // independently readable on a new Mac without its original -wal / -shm.
        guard sqlite3_backup_finish(backup) == SQLITE_OK, status == SQLITE_DONE,
              sqlite3_exec(output, "PRAGMA journal_mode=DELETE", nil, nil, nil) == SQLITE_OK
        else { throw FullBackupError.storageUnavailable }
    }
}
