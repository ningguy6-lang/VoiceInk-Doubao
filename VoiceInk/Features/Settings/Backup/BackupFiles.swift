import Darwin
import Foundation

enum BackupFiles {
    /// Distinguish an absent optional directory from one we couldn't read.
    static func info(_ url: URL) throws -> stat? {
        var value = stat()
        if lstat(url.path, &value) == 0 { return value }
        let code = errno
        if code == ENOENT { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO, userInfo: [NSFilePathErrorKey: url.path])
    }

    static func size(_ url: URL) throws -> Int64 {
        guard let info = try info(url), info.st_mode & S_IFMT == S_IFREG else { throw FullBackupError.invalidArchive }
        return info.st_size
    }

    static func requireSpace(_ bytes: Int64, at directory: URL) throws {
        // Capacity reporting is optional on some external volumes. Actual writes
        // still propagate ENOSPC and leave the destination intact.
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = values?.volumeAvailableCapacityForImportantUsage, available >= 0, bytes > available {
            throw FullBackupError.diskSpace(bytes, available)
        }
    }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Write a private sibling on the destination volume. Replace an existing
    /// file only after the complete, synchronized copy is ready.
    static func export(_ source: URL, to destination: URL, progress: Progress? = nil) throws {
        let directory = destination.deletingLastPathComponent()
        let size = try size(source)
        try requireSpace(size, at: directory)
        let workspace = directory.appendingPathComponent(".VoiceInk-export-" + UUID().uuidString)
        try FullBackupLocations.privateDirectory(workspace)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let staged = workspace.appendingPathComponent("backup")
        try Data().write(to: staged, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: staged)
        var written: Int64 = 0
        progress?.totalUnitCount = size
        do {
            while let data = try input.read(upToCount: 1 << 20), !data.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: data)
                written += Int64(data.count)
                progress?.completedUnitCount = written
            }
            guard written == size else { throw FullBackupError.fileChanged }
            try output.synchronize()
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
        try Task.checkCancellation()
        guard rename(staged.path, destination.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
