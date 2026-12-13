import Foundation
import SwiftUI

struct BackupServerLogin {
    let address: String
    let username: String
    let password: String

    func connect(progress: Progress? = nil) throws -> WebDAVBackupClient {
        try WebDAVBackupClient(address: address, username: username, password: password, progress: progress)
    }
}

@MainActor
final class FullBackupPanelModel: ObservableObject {
    enum Destination { case local(URL), webDAV(BackupServerLogin) }
    enum Source { case local(URL), webDAV(RemoteBackup, BackupServerLogin) }

    @Published private(set) var pending = false
    @Published private(set) var saved: SavedWebDAVUpload?
    @Published private(set) var unreadableUpload = false
    @Published private(set) var nameConflict = false
    @Published private(set) var review: FullBackupReview?
    @Published private(set) var reviewingName = ""
    @Published private(set) var entries: [RemoteBackup] = []
    @Published private(set) var status = ""
    @Published private(set) var failed = false
    @Published private(set) var progress: Progress?
    @Published private var operation: Task<Void, Never>?
    var busy: Bool { operation != nil }

    let vaultSession = BackupVaultSession()
    private let restore: FullBackupRestore
    private let uploads: WebDAVUploadStore

    init(restore: FullBackupRestore = FullBackupRestore(locations: .current, settings: .current)) {
        self.restore = restore
        uploads = WebDAVUploadStore(locations: restore.locations)
    }

    func load() {
        pending = restore.isPending
        do { saved = try uploads.current(); unreadableUpload = false }
        catch { saved = nil; unreadableUpload = uploads.exists; report(error) }
    }

    func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        failed = false
        operation = Task {
            defer { operation = nil; progress = nil }
            do { try await action() }
            catch {
                vaultSession.clear()
                if Task.isCancelled { status = backupText("Canceled") } else { report(error) }
            }
        }
    }

    func cancel() { vaultSession.clear(); operation?.cancel() }

    func vaultSecrets(_ need: BackupVault.Need, login: BackupServerLogin, reference: String,
                      listing: Bool = false, preview: Bool = false) async throws -> BackupVault.Secrets {
        status = "正在等待 1Password 授权…"
        return try await vaultSession.access(need, login: login, reference: reference,
                                             listing: listing, preview: preview)
    }

    func saveInVault(login: BackupServerLogin, password: String) async throws -> String {
        vaultSession.clear()
        status = "正在创建 1Password 备份条目…"
        let ref = try await BackupVault().create(login: login, backupPassword: password)
        status = "已在 1Password 中创建「VoiceInk 备份」。"
        return ref
    }
    func clearListing() { vaultSession.clear(); entries = []; if !busy { status = "" } }
    func clearReview() { review = nil; reviewingName = ""; status = "" }
    func report(_ error: Error) { failed = true; status = error.localizedDescription }

    private func stage(_ message: String) -> Progress {
        let meter = Progress(totalUnitCount: -1)
        status = message
        progress = meter
        return meter
    }

    func test(_ login: BackupServerLogin) async throws {
        let dav = try login.connect()
        defer { dav.close() }
        status = backupText("Testing directory access…")
        try await dav.testConnection()
        status = backupText("WebDAV directory is accessible.")
    }

    func list(_ login: BackupServerLogin) async throws {
        let dav = try login.connect()
        defer { dav.close() }
        entries = []
        status = backupText("Reading WebDAV directory…")
        entries = try await dav.list()
        status = entries.isEmpty ? backupText("No VoiceInk backups in this directory.") : ""
    }

    func create(_ destination: Destination, password: String?, saveChanges: () throws -> Void) async throws {
        let transfer = Progress(totalUnitCount: -1)
        let dav: WebDAVBackupClient?
        if case .webDAV(let login) = destination {
            guard !uploads.exists else { throw FullBackupError.uploadBusy }
            dav = try login.connect(progress: transfer)
        } else {
            if case .local(let url) = destination { try restore.locations.validateExportDestination(url) }
            dav = nil
        }
        defer { dav?.close() }
        try saveChanges()
        let work = try restore.workspace()
        defer { try? FileManager.default.removeItem(at: work) }
        let name = WebDAVBackupClient.name(encrypted: password != nil)
        let zip = work.appendingPathComponent("backup.zip")
        let store = restore
        let packing = stage(backupText("Collecting settings, history, recordings and models…"))
        try await backupWorker {
            let state = try store.settings.capture()
            try FullBackupArchive(locations: store.locations).write(
                to: zip, scratch: work, state: password == nil ? state.withoutCredentials() : state, progress: packing
            )
        }
        let file: URL
        if let password {
            file = work.appendingPathComponent(name)
            let meter = stage(backupText("Encrypting backup…"))
            try await backupWorker { try BackupEncryption.current.encrypt(zip, to: file, password: password, progress: meter) }
            try FileManager.default.removeItem(at: zip)
        } else { file = zip }
        try Task.checkCancellation()
        switch destination {
        case .local(let url):
            let meter = stage(backupText("Saving local backup…"))
            try await backupWorker { try BackupFiles.export(file, to: url, progress: meter) }
            status = backupText("Saved") + " " + url.lastPathComponent
        case .webDAV:
            guard let dav else { throw FullBackupError.invalidServer }
            let upload = try uploads.enqueue(file, name: name, for: dav)
            saved = upload
            try await send(upload, client: dav, meter: transfer)
        }
    }

    func retry(_ upload: SavedWebDAVUpload, password: String, useNewName: Bool = false) async throws {
        let item = useNewName ? try uploads.newName(for: upload) : upload
        saved = item
        let meter = Progress(totalUnitCount: -1)
        let dav = try WebDAVBackupClient(address: item.directory.absoluteString, username: item.username, password: password, progress: meter)
        defer { dav.close() }
        try await send(item, client: dav, meter: meter)
    }

    private func send(_ upload: SavedWebDAVUpload, client: WebDAVBackupClient, meter: Progress) async throws {
        progress = meter
        status = backupText("Uploading to WebDAV…")
        nameConflict = false
        do {
            try await uploads.send(upload, using: client) {
                await MainActor.run { self.status = backupText("Comparing the copy already on WebDAV…") }
            }
        } catch {
            if case FullBackupError.uploadConflict = error { nameConflict = true }
            throw error
        }
        saved = nil
        status = backupText("Uploaded") + " " + upload.name
    }

    func exportSaved(_ upload: SavedWebDAVUpload, to url: URL) async throws {
        try restore.locations.validateExportDestination(url)
        let meter = stage(backupText("Saving local backup…"))
        let queue = uploads
        try await backupWorker { try queue.export(upload, to: url, progress: meter) }
        status = backupText("Saved") + " " + url.lastPathComponent
    }

    func discardUpload() {
        do {
            try uploads.discard(saved)
            saved = nil
            unreadableUpload = false
            nameConflict = false
            status = ""
        } catch { load(); report(error) }
    }

    func inspect(_ source: Source, password: String) async throws {
        let work = try restore.workspace()
        defer { try? FileManager.default.removeItem(at: work) }
        let file: URL
        switch source {
        case .local(let url):
            file = url
            reviewingName = url.lastPathComponent
        case .webDAV(let entry, let login):
            if let size = entry.size { try BackupFiles.requireSpace(size, at: work) }
            let dav = try login.connect(progress: stage(backupText("Downloading backup…")))
            defer { dav.close() }
            file = work.appendingPathComponent("download")
            try await dav.download(entry.name, to: file)
            reviewingName = entry.name
        }
        let meter = stage(backupText("Verifying backup and preparing restore…"))
        let store = restore
        review = try await backupWorker { try store.review(file, password: password, progress: meter) }
        status = ""
    }

    func confirmRestore() {
        guard let review else { return }
        do {
            try restore.schedule(review)
            clearReview()
            pending = true
        } catch { report(error) }
    }

    func discardRestore() {
        do { try restore.discardPrepared(); pending = false; status = "" }
        catch { report(error) }
    }
}

private func backupWorker<T>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    let task = Task.detached(priority: .utility) { try work() }
    return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
}
