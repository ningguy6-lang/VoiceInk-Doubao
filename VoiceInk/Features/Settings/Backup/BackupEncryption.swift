import Clibsodium
import Foundation
import Sodium

func backupText(_ key: String) -> String {
    NSLocalizedString(key, tableName: "FullBackup", comment: "")
}

enum FullBackupError: LocalizedError {
    case invalidArchive, unsupportedFormat, authentication, passwordRequired, encryption, invalidServer
    case invalidResponse, pendingRestore, storageUnavailable, fileChanged, recordingInProgress
    case http(Int)
    case diskSpace(Int64, Int64)
    case stagedDataChanged, uploadBusy, uploadConflict, uploadDestination, cachedUploadChanged, exportInsideData

    var errorDescription: String? {
        switch self {
        case .invalidArchive: return backupText("The backup is incomplete or damaged.")
        case .unsupportedFormat: return backupText("This version of VoiceInk cannot read this backup format.")
        case .authentication: return backupText("The backup password is incorrect or the encrypted file is damaged.")
        case .passwordRequired: return backupText("Enter the password used to encrypt this backup.")
        case .encryption: return backupText("VoiceInk could not encrypt the backup.")
        case .invalidServer: return backupText("Enter a WebDAV directory URL beginning with https:// or http://.")
        case .invalidResponse: return backupText("The server did not return a valid WebDAV response.")
        case .pendingRestore: return backupText("A restore is already prepared. Reopen VoiceInk to finish it.")
        case .storageUnavailable: return backupText("VoiceInk could not access all of its saved databases.")
        case .fileChanged: return backupText("A file changed during backup. Finish recording or downloading models and try again.")
        case .recordingInProgress: return backupText("Finish the current recording or transcription before starting a full backup.")
        case .diskSpace(let needed, let available):
            return String(format: backupText("This step needs %@ of disk space. %@ is available."), BackupFiles.format(needed), BackupFiles.format(available))
        case .stagedDataChanged: return backupText("The verified restore files changed. Discard this restore and select the original backup again.")
        case .uploadBusy: return backupText("Another backup operation is using the saved upload. Try again when it finishes.")
        case .uploadConflict: return backupText("A different file already uses this server filename. Save your local copy or choose a new upload name.")
        case .uploadDestination: return backupText("This saved upload belongs to a different WebDAV directory or account.")
        case .cachedUploadChanged: return backupText("The saved upload changed or is incomplete. Reopen the backup window to check it.")
        case .exportInsideData: return backupText("Choose a destination outside VoiceInk’s data folders so the backup does not include itself.")
        case .http(401), .http(403): return backupText("WebDAV denied access. Check the username, app password and directory permissions.")
        case .http(404): return backupText("WebDAV could not find this directory or backup. Check the directory URL.")
        case .http(507): return backupText("The WebDAV server is out of storage space.")
        case .http(let status):
            return String(format: backupText("The WebDAV server returned HTTP %d."), status)
        }
    }
}

// A suite ID fixes its KDF, parameters, framing and authentication rules for the life
// of the format. Future writers can select a new suite while keeping old readers.
protocol BackupCipher {
    var suiteID: UInt8 { get }
    func encrypt(_ input: FileHandle, into output: FileHandle, password: String, prefix: Data, progress: Progress?) throws
    func decrypt(_ input: FileHandle, into output: FileHandle, password: String, prefix: Data, progress: Progress?) throws
}

struct BackupEncryption {
    private static let magic = Data("VoiceInkEnc".utf8)
    let writer: any BackupCipher
    let readers: [any BackupCipher]

    static let current = BackupEncryption(writer: SodiumBackupCipher(), readers: [SodiumBackupCipher()])

    func encrypt(_ source: URL, to destination: URL, password: String, progress: Progress? = nil) throws {
        guard !password.isEmpty else { throw FullBackupError.passwordRequired }
        try transform(source, to: destination, progress: progress) { input, output in
            let prefix = Self.magic + [1, writer.suiteID]
            try output.write(contentsOf: prefix)
            try writer.encrypt(input, into: output, password: password, prefix: prefix, progress: progress)
        }
    }

    func decrypt(_ source: URL, to destination: URL, password: String, progress: Progress? = nil) throws {
        guard !password.isEmpty else { throw FullBackupError.passwordRequired }
        try transform(source, to: destination, progress: progress) { input, output in
            let prefix = try input.backupRead(Self.magic.count + 2)
            guard prefix.starts(with: Self.magic), prefix[Self.magic.count] == 1,
                let cipher = readers.first(where: { $0.suiteID == prefix.last })
            else { throw FullBackupError.unsupportedFormat }
            try cipher.decrypt(input, into: output, password: password, prefix: prefix, progress: progress)
        }
    }

    static func isEncrypted(_ file: URL) throws -> Bool {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        return try input.read(upToCount: magic.count) == magic
    }

    private func transform(_ source: URL, to destination: URL, progress: Progress?, operation: (FileHandle, FileHandle) throws -> Void) throws {
        let size = try BackupFiles.size(source)
        try BackupFiles.requireSpace(size, at: destination.deletingLastPathComponent())
        progress?.totalUnitCount = size
        progress?.completedUnitCount = 0
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try Data().write(to: destination, options: .withoutOverwriting)
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            let output = try FileHandle(forWritingTo: destination)
            do {
                try operation(input, output)
                try output.close()
            } catch {
                try? output.close()
                throw error
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
}

private extension FileHandle {
    func backupRead(_ count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let more = try read(upToCount: count - data.count), !more.isEmpty else {
                throw FullBackupError.authentication
            }
            data.append(more)
        }
        return data
    }
}

private struct SodiumBackupCipher: BackupCipher {
    let suiteID: UInt8 = 1
    private let chunkSize = 1 << 20
    private typealias Stream = SecretStream.XChaCha20Poly1305

    private func key(_ password: String, salt: [UInt8]) throws -> [UInt8] {
        // Pass UTF-8 directly to the C API so every Unicode password is supported.
        var key = [UInt8](repeating: 0, count: Stream.KeyBytes)
        let count = key.count
        let status = password.withCString { bytes in
            crypto_pwhash(&key, UInt64(count), bytes, UInt64(password.utf8.count), salt,
                          3, 64 * 1024 * 1024, crypto_pwhash_alg_argon2id13())
        }
        guard status == 0 else { throw FullBackupError.encryption }
        return key
    }

    func encrypt(_ input: FileHandle, into output: FileHandle, password: String, prefix: Data, progress: Progress?) throws {
        let sodium = Sodium()
        guard let salt = sodium.randomBytes.buf(length: sodium.pwHash.SaltBytes),
            let stream = sodium.secretStream.xchacha20poly1305.initPush(secretKey: try key(password, salt: salt))
        else { throw FullBackupError.encryption }
        let header = salt + stream.header()
        let associatedData = Array(prefix) + header
        try output.write(contentsOf: header)
        while true {
            try Task.checkCancellation()
            let chunk = try input.read(upToCount: chunkSize) ?? Data()
            let final = chunk.isEmpty
            guard let sealed = stream.push(message: Array(chunk), tag: final ? .FINAL : .MESSAGE, ad: associatedData)
            else { throw FullBackupError.encryption }
            var length = UInt32(sealed.count).bigEndian
            try withUnsafeBytes(of: &length) { try output.write(contentsOf: $0) }
            try output.write(contentsOf: sealed)
            progress?.completedUnitCount += Int64(chunk.count)
            if final { return }
        }
    }

    func decrypt(_ input: FileHandle, into output: FileHandle, password: String, prefix: Data, progress: Progress?) throws {
        let sodium = Sodium()
        let salt = Array(try input.backupRead(sodium.pwHash.SaltBytes))
        let header = Array(try input.backupRead(Stream.HeaderBytes))
        let associatedData = Array(prefix) + salt + header
        progress?.completedUnitCount = Int64(associatedData.count)
        guard let stream = sodium.secretStream.xchacha20poly1305.initPull(secretKey: try key(password, salt: salt), header: header)
        else { throw FullBackupError.authentication }
        while true {
            try Task.checkCancellation()
            let length = try input.backupRead(4).reduce(0) { ($0 << 8) | Int($1) }
            guard (Stream.ABytes...(chunkSize + Stream.ABytes)).contains(length),
                let (bytes, tag) = stream.pull(cipherText: Array(try input.backupRead(length)), ad: associatedData)
            else { throw FullBackupError.authentication }
            progress?.completedUnitCount += Int64(4 + length)
            switch tag {
            case .MESSAGE where !bytes.isEmpty:
                try output.write(contentsOf: bytes)
            case .FINAL where bytes.isEmpty:
                guard (try input.read(upToCount: 1) ?? Data()).isEmpty else { throw FullBackupError.authentication }
                return
            default:
                throw FullBackupError.authentication
            }
        }
    }
}
