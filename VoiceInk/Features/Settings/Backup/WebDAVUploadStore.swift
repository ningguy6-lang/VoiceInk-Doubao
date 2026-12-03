import Darwin
import Foundation

struct SavedWebDAVUpload: Codable, Equatable {
    let id: UUID
    var name: String
    let directory: URL
    let username: String
    let bytes: Int64
    let createdAt: Date
    fileprivate let changedSeconds: Int
    fileprivate let changedNanoseconds: Int
}

/// A complete upload survives loss of connectivity, cancellation and app restarts.
/// Only an explicit upload or retry action sends this file to its original account.
struct WebDAVUploadStore {
    let locations: FullBackupLocations
    private let fm = FileManager.default
    private var directory: URL { locations.restoreDirectory.appendingPathComponent(locations.pendingFolderName + "-upload") }
    private var metadata: URL { directory.appendingPathComponent("upload.json") }
    private var payload: URL { directory.appendingPathComponent("payload") }

    var exists: Bool { fm.fileExists(atPath: directory.path) }

    func current() throws -> SavedWebDAVUpload? {
        guard try BackupFiles.info(directory) != nil else { return nil }
        let upload = try JSONDecoder().decode(SavedWebDAVUpload.self, from: Data(contentsOf: metadata))
        guard WebDAVBackupClient.isBackupName(upload.name), let info = try BackupFiles.info(payload),
              info.st_mode & S_IFMT == S_IFREG, info.st_size == upload.bytes,
              info.st_ctimespec.tv_sec == upload.changedSeconds, info.st_ctimespec.tv_nsec == upload.changedNanoseconds
        else { throw FullBackupError.cachedUploadChanged }
        return upload
    }

    private func lease() throws -> FileHandle {
        try FullBackupLocations.privateDirectory(locations.restoreDirectory)
        let fd = open(directory.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw FullBackupError.uploadBusy }
        return handle
    }

    func enqueue(_ file: URL, name: String, for client: WebDAVBackupClient) throws -> SavedWebDAVUpload {
        let lock = try lease()
        defer { try? lock.close() }
        guard !exists else { throw FullBackupError.uploadBusy }
        guard WebDAVBackupClient.isBackupName(name) else { throw FullBackupError.invalidArchive }
        let work = locations.restoreDirectory.appendingPathComponent("work-" + UUID().uuidString)
        try FullBackupLocations.privateDirectory(work)
        defer { try? fm.removeItem(at: work) }
        let staged = work.appendingPathComponent("payload")
        try fm.moveItem(at: file, to: staged)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
        guard let info = try BackupFiles.info(staged), info.st_mode & S_IFMT == S_IFREG else { throw FullBackupError.invalidArchive }
        let upload = SavedWebDAVUpload(id: UUID(), name: name, directory: client.directory, username: client.username,
                                       bytes: info.st_size, createdAt: Date(), changedSeconds: info.st_ctimespec.tv_sec,
                                       changedNanoseconds: info.st_ctimespec.tv_nsec)
        try JSONEncoder().encode(upload).write(to: work.appendingPathComponent("upload.json"), options: .atomic)
        try fm.moveItem(at: work, to: directory)
        return upload
    }

    func send(_ upload: SavedWebDAVUpload, using client: WebDAVBackupClient,
              checkingExisting: () async -> Void = {}) async throws {
        let lock = try lease()
        defer { try? lock.close() }
        guard try current() == upload else { throw FullBackupError.cachedUploadChanged }
        guard upload.directory == client.directory, upload.username == client.username else { throw FullBackupError.uploadDestination }
        do {
            try await client.upload(payload, name: upload.name)
        } catch FullBackupError.http(412) {
            // The previous PUT may have committed before the connection dropped.
            // A size or ETag match alone cannot establish that the bytes are ours.
            await checkingExisting()
            let work = locations.restoreDirectory.appendingPathComponent("work-" + UUID().uuidString)
            try FullBackupLocations.privateDirectory(work)
            defer { try? fm.removeItem(at: work) }
            try BackupFiles.requireSpace(upload.bytes, at: work)
            let remote = work.appendingPathComponent("remote")
            try await client.download(upload.name, to: remote)
            guard try Self.contentsMatch(payload, remote) else { throw FullBackupError.uploadConflict }
        }
        try retire()
    }

    func newName(for upload: SavedWebDAVUpload) throws -> SavedWebDAVUpload {
        let lock = try lease()
        defer { try? lock.close() }
        guard var item = try current(), item == upload else { throw FullBackupError.cachedUploadChanged }
        item.name = WebDAVBackupClient.name(encrypted: upload.name.hasSuffix(".vibak"), now: upload.createdAt)
        try JSONEncoder().encode(item).write(to: metadata, options: .atomic)
        return item
    }

    func export(_ upload: SavedWebDAVUpload, to destination: URL, progress: Progress?) throws {
        let lock = try lease()
        defer { try? lock.close() }
        guard try current() == upload else { throw FullBackupError.cachedUploadChanged }
        try BackupFiles.export(payload, to: destination, progress: progress)
    }

    /// The UI can explicitly discard even an unreadable local ticket.
    func discard(_ expected: SavedWebDAVUpload?) throws {
        let lock = try lease()
        defer { try? lock.close() }
        guard exists else { return }
        if let expected {
            guard try current() == expected else { throw FullBackupError.cachedUploadChanged }
        } else if (try? current()) != nil {
            throw FullBackupError.cachedUploadChanged
        }
        try retire()
    }

    private func retire() throws {
        let retired = locations.restoreDirectory.appendingPathComponent("retired-" + UUID().uuidString)
        try fm.moveItem(at: directory, to: retired)
        try? fm.removeItem(at: retired)
    }

    private static func contentsMatch(_ first: URL, _ second: URL) throws -> Bool {
        guard try BackupFiles.size(first) == BackupFiles.size(second) else { return false }
        let a = try FileHandle(forReadingFrom: first)
        defer { try? a.close() }
        let b = try FileHandle(forReadingFrom: second)
        defer { try? b.close() }
        while true {
            try Task.checkCancellation()
            let left = try a.read(upToCount: 1 << 20) ?? Data()
            let right = try b.read(upToCount: 1 << 20) ?? Data()
            guard left == right else { return false }
            if left.isEmpty { return true }
        }
    }
}
