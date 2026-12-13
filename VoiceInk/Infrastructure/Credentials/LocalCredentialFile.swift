// SPDX-License-Identifier: GPL-3.0-or-later
#if LOCAL_BUILD
import Darwin
import Foundation

/// Keep the original path, supporting an atomic upgrade. Pin the parent descriptor so a
/// replacement symlink cannot redirect the read, permission change or rename.
struct LocalCredentialFile {
    let directory: URL
    private let name = "local-credentials.json"
    private let limit = 8 * 1_048_576

    private func openDirectory(create: Bool) throws -> Int32? {
        if create {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        }
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            if !create && errno == ENOENT { return nil }
            throw CocoaError(.fileReadNoPermission)
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), !create || fchmod(fd, 0o700) == 0 else {
            close(fd)
            throw CocoaError(.fileReadNoPermission)
        }
        return fd
    }

    private func isOwnedFile(_ info: stat) -> Bool {
        (info.st_mode & S_IFMT) == S_IFREG && info.st_uid == getuid() && info.st_nlink == 1
    }

    func readRaw() throws -> Data? {
        guard let parent = try openDirectory(create: false) else { return nil }
        defer { close(parent) }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw CocoaError(.fileReadNoPermission)
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, isOwnedFile(info) else { throw CocoaError(.fileReadNoPermission) }
        guard info.st_size >= 0, info.st_size <= limit else { throw CocoaError(.fileReadTooLarge) }
        let data = try file.read(upToCount: Int(info.st_size) + 1) ?? Data()
        guard data.count == info.st_size else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    func read(using cipher: LocalCredentialCipher? = nil) throws -> [String: Data] {
        guard let bytes = try readRaw() else {
            if cipher != nil { throw CredentialProtectionError.unreadable }
            return [:]
        }
        if let cipher { return try cipher.open(bytes) }
        return try JSONDecoder().decode([String: Data].self, from: bytes)
    }

    func write(_ items: [String: Data], using cipher: LocalCredentialCipher? = nil) throws {
        let data: Data
        if let cipher {
            data = try cipher.seal(items)
            guard try cipher.open(data) == items else { throw CredentialProtectionError.unreadable }
        } else {
            data = try JSONEncoder().encode(items)
        }
        guard data.count <= limit else { throw CocoaError(.fileWriteOutOfSpace) }
        guard let parent = try openDirectory(create: true) else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(parent) }
        var info = stat()
        if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard isOwnedFile(info) else { throw CocoaError(.fileWriteNoPermission) }
        } else if errno != ENOENT {
            throw CocoaError(.fileWriteNoPermission)
        }
        let temp = ".credentials-\(UUID().uuidString)"
        let fd = openat(parent, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            try file.synchronize()
            try file.close()
            guard renameat(parent, temp, parent, name) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            try? file.close()
            unlinkat(parent, temp, 0)
            throw error
        }
    }
}
#endif
