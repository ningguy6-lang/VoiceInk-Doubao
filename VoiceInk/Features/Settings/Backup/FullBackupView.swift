import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct FullBackupView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("webDAVBackupDirectory") private var address = ""
    @AppStorage("webDAVBackupUsername") private var username = ""
    @StateObject private var model: FullBackupPanelModel
    @AppStorage(BackupVault.referencePreference) private var vaultReference = ""
    #if LOCAL_BUILD
    @AppStorage("VoiceInk.security.useBackupVault") private var useVault = KeychainService.shared.isProtected
    #else
    @AppStorage("VoiceInk.security.useBackupVault") private var useVault = false
    #endif
    @State private var settingUpVault = false
    @State private var loginPassword = ""
    @State private var encrypted = true
    @State private var password = ""
    @State private var confirmation = ""
    @State private var restoring: Bool
    @State private var useWebDAV = true
    @State private var remote = ""
    @State private var local: URL?
    @State private var localEncrypted = false
    @State private var confirmationDialog: Confirmation?
    let saveChanges: (() throws -> Void)?

    private enum Confirmation: String, Identifiable {
        case restore, discardUpload
        var id: String { rawValue }
    }

    init(restore: FullBackupRestore = FullBackupRestore(locations: .current, settings: .current), saveChanges: (() throws -> Void)? = nil) {
        self.saveChanges = saveChanges
        _model = StateObject(wrappedValue: FullBackupPanelModel(restore: restore))
        _restoring = State(initialValue: saveChanges == nil)
    }

    private var upload: SavedWebDAVUpload? { !restoring && useWebDAV ? model.saved : nil }
    private var login: BackupServerLogin {
        BackupServerLogin(address: upload?.directory.absoluteString ?? address, username: upload?.username ?? username, password: loginPassword)
    }
    private var account: [String] { [WebDAVBackupClient.directoryURL(login.address)?.absoluteString ?? login.address, login.username] }
    private var selectedEntry: RemoteBackup? { model.entries.first { $0.name == remote } }
    private var needsPassword: Bool { useWebDAV ? selectedEntry?.encrypted == true : localEncrypted }
    private var offersVault: Bool { useWebDAV || (restoring ? needsPassword : encrypted) }
    private var vaultActive: Bool { useVault && offersVault && !settingUpVault }
    private var title: String {
        if model.review != nil { return backupText("Review backup") }
        return backupText(restoring || model.pending ? "Restore full backup" : "Full backup")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.title2.bold())
                Spacer()
                Button(backupText("Done")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.busy)
            }
            .padding()
            Divider()
            if model.pending { pendingView } else if let review = model.review { reviewView(review) } else {
                Form {
                    if saveChanges != nil {
                        Picker(backupText("Action"), selection: $restoring) {
                            Text(backupText("Back up")).tag(false)
                            Text(backupText("Restore")).tag(true)
                        }.pickerStyle(.segmented).labelsHidden()
                    }
                    LabeledContent(backupText(restoring ? "Backup source" : "Save to")) {
                        Picker(backupText(restoring ? "Backup source" : "Save to"), selection: $useWebDAV) {
                            Text(verbatim: "WebDAV").tag(true)
                            Text(backupText("This Mac")).tag(false)
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                    if offersVault { vaultSection }
                    if useWebDAV { connectionSection }
                    if settingUpVault { vaultSetup }
                    else if restoring { restoreSection }
                    else if useWebDAV && (upload != nil || model.unreadableUpload) { savedUploadSection }
                    else { createSection }
                }
                .formStyle(.grouped)
                .disabled(model.busy)
                if !settingUpVault && (restoring || !useWebDAV || (!model.unreadableUpload && upload == nil)) {
                    Divider()
                    HStack {
                        Spacer()
                        if restoring {
                            Button(backupText("Verify and preview"), action: inspect)
                                .disabled((useWebDAV ? selectedEntry == nil : local == nil) || (needsPassword && !vaultActive && password.isEmpty))
                        } else {
                            Button(backupText(useWebDAV ? "Upload full backup" : "Save full backup…"), action: create)
                                .disabled((useWebDAV && address.isEmpty) || (encrypted && !vaultActive && (password.isEmpty || password != confirmation)))
                        }
                    }
                    .accessibilityIdentifier("fullBackupPrimaryAction")
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy)
                    .padding(.horizontal).padding(.vertical, 10)
                }
            }
            if model.busy || !model.status.isEmpty { statusBar }
        }
        .frame(width: 560, height: model.pending ? 245 : 580)
        .interactiveDismissDisabled(model.busy)
        .onAppear { model.load() }
        .onChange(of: account) { _, _ in connectionChanged() }
        .onChange(of: model.saved?.id) { _, id in
            if id != nil { password = ""; confirmation = "" }
        }
        .onChange(of: restoring) { _, _ in resetInputs() }
        .onChange(of: useWebDAV) { _, _ in resetInputs() }
        .onChange(of: useVault) { _, _ in resetInputs() }
        .onDisappear {
            resetInputs()
            if !model.busy { model.clearReview() } else { model.cancel() }
        }
        .alert(item: $confirmationDialog) { action in
            switch action {
            case .restore:
                Alert(title: Text(backupText("Replace this Mac’s VoiceInk data?")),
                      message: Text(model.reviewingName + "\n\n" + (model.review?.preservesCredentials == true
                            ? "设置、历史记录、录音和模型将在下次启动时替换。本机 API 密钥会保留。"
                            : backupText("Settings, keys, history, recordings and app-managed models will be replaced when you reopen VoiceInk."))),
                      primaryButton: .destructive(Text(backupText("Prepare restore")), action: model.confirmRestore),
                      secondaryButton: .cancel(Text(backupText("Cancel"))))
            case .discardUpload:
                Alert(title: Text(backupText("Discard the saved upload on this Mac?")),
                      message: Text(backupText("You can create a fresh backup after discarding this local upload.")),
                      primaryButton: .destructive(Text(backupText("Discard saved upload")), action: model.discardUpload),
                      secondaryButton: .cancel(Text(backupText("Cancel"))))
            }
        }
    }

    private var vaultSection: some View {
        Section {
            Toggle("使用 1Password", isOn: $useVault)
            if useVault && !settingUpVault {
                HStack {
                    Label("VoiceInk 备份", systemImage: "lock.shield")
                    Spacer()
                    if useWebDAV && upload == nil {
                        Button(vaultReference.isEmpty ? "首次设置…" : "新建条目…") {
                            resetInputs()
                            settingUpVault = true
                        }
                    }
                }
                Text(useWebDAV
                    ? "加密备份和恢复各读取一次所需密码。已有同名条目可直接使用。"
                    : "只读取备份密码。恢复使用其他密码的旧备份时，请切换为手动输入。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var vaultSetup: some View {
        Section("创建「VoiceInk 备份」") {
            SecureField("WebDAV 登录密码", text: $loginPassword)
            SecureField("备份加密密码（留空自动生成）", text: $password)
            if !password.isEmpty {
                SecureField("确认备份加密密码", text: $confirmation)
            }
            Text("把 HTTPS 目录、用户名和两个独立密码存入 1Password 的默认私人保险库。恢复旧备份请填原加密密码。新建条目不会覆盖旧条目。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("取消") { resetInputs() }
                Spacer()
                Button("保存到 1Password") {
                    model.run {
                        defer { clearPasswords() }
                        vaultReference = try await model.saveInVault(login: login, password: password)
                        settingUpVault = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(address.isEmpty || username.isEmpty || loginPassword.isEmpty
                          || (!password.isEmpty && confirmation != password))
            }
        }
    }

    private var connectionSection: some View {
        Section(backupText("WebDAV connection")) {
            if let upload {
                LabeledContent(backupText("Directory URL"), value: upload.directory.absoluteString)
                if !upload.username.isEmpty { LabeledContent(backupText("Username"), value: upload.username) }
            } else {
                TextField(backupText("Directory URL"), text: $address, prompt: Text(verbatim: "https://…/dav/"))
                TextField(backupText("Username"), text: $username)
            }
            if !useVault { SecureField(backupText("WebDAV password"), text: $loginPassword) }
            if login.address.lowercased().hasPrefix("http://") {
                Text(backupText("HTTP sends your WebDAV login over an unencrypted connection.")).foregroundStyle(.orange)
            }
            if !settingUpVault {
                Button(backupText("Test directory access")) {
                    model.run {
                        let access = try await credentials(.server)
                        try await model.test(access.login)
                    }
                }.disabled(login.address.isEmpty)
            }
        }
    }

    private var createSection: some View {
        Section(backupText("Backup contents")) {
            Text(encrypted
                ? backupText("Includes settings, modes, shortcuts, dictionary, history, recordings, provider keys, custom sounds and downloaded VoiceInk models.")
                : backupText("Plain ZIP includes readable transcripts and recordings. Provider keys are omitted and local keys are kept on restore."))
                .foregroundStyle(encrypted ? Color.primary : Color.orange)
            LabeledContent(backupText("Backup format")) {
                Picker(backupText("Backup format"), selection: $encrypted) {
                    Text(backupText("Encrypted backup")).tag(true)
                    Text(backupText("Plain ZIP")).tag(false)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if encrypted && !vaultActive {
                SecureField(backupText("Backup password"), text: $password)
                SecureField(backupText("Confirm backup password"), text: $confirmation)
                if !confirmation.isEmpty && confirmation != password {
                    Text(backupText("The backup passwords do not match.")).foregroundStyle(.red)
                }
                Text(backupText("Keep this password to restore on any Mac. VoiceInk cannot recover it.")).font(.caption)
            }
        }
    }

    private var savedUploadSection: some View {
        Section(backupText("Saved upload")) {
            if let upload {
                LabeledContent(backupText("Created"), value: upload.createdAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent(backupText("Backup file"), value: upload.name)
                LabeledContent(backupText("File size"), value: BackupFiles.format(upload.bytes))
                Text(backupText("The packed file is saved on this Mac. Retry sends the same file again."))
                    .font(.caption)
                HStack {
                    Button(backupText(model.nameConflict ? "Retry with a new name" : "Retry upload")) {
                        model.run {
                            let access = try await credentials(.server)
                            try await model.retry(upload, password: access.login.password, useNewName: model.nameConflict)
                        }
                    }.buttonStyle(.borderedProminent)
                    Button(backupText("Save a copy…")) {
                        guard let url = saveURL(name: upload.name) else { return }
                        model.run { try await model.exportSaved(upload, to: url) }
                    }
                }
            }
            Button(backupText("Discard saved upload"), role: .destructive) { confirmationDialog = .discardUpload }
        }
    }

    private var restoreSection: some View {
        Section(backupText("Choose a backup")) {
            if useWebDAV {
                Button(backupText("List WebDAV backups")) {
                    model.run {
                        let access = try await credentials(.encryptedRemote, listing: true)
                        try await model.list(access.login)
                        if model.entries.isEmpty { model.vaultSession.clear() }
                        remote = model.entries.first?.name ?? ""
                    }
                }.disabled(address.isEmpty)
                if !model.entries.isEmpty {
                    Picker(backupText("Server backup"), selection: $remote) {
                        ForEach(model.entries) { entry in Text(verbatim: entry.label).tag(entry.name).help(entry.name) }
                    }
                    if let selectedEntry, selectedEntry.date != nil {
                        Text(verbatim: selectedEntry.name).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            } else {
                Button(backupText("Choose local file…"), action: chooseLocal)
                if let local { LabeledContent(backupText("Local file"), value: local.lastPathComponent) }
            }
            if needsPassword && !vaultActive { SecureField(backupText("Backup password"), text: $password) }
        }
    }

    private func reviewView(_ review: FullBackupReview) -> some View {
        VStack(spacing: 0) {
            Form {
                Section(backupText("Verified backup")) {
                    LabeledContent(backupText("Backup file"), value: model.reviewingName)
                    if let date = review.contents.createdAt {
                        LabeledContent(backupText("Created"), value: date.formatted(date: .abbreviated, time: .standard))
                    }
                    if let version = review.contents.appVersion { LabeledContent("VoiceInk", value: version) }
                    LabeledContent(backupText("Restored file size"), value: BackupFiles.format(review.contents.bytes))
                    LabeledContent(backupText("Backup format"), value: backupText(review.encrypted ? "Encrypted backup" : "Plain ZIP"))
                }
                Section(backupText("Backup contents")) {
                    LabeledContent(backupText("Transcriptions"), value: review.historyCount.formatted())
                    LabeledContent(backupText("Recording files"), value: review.contents.recordings.formatted())
                    LabeledContent(backupText("Dictionary words"), value: review.wordCount.formatted())
                    LabeledContent(backupText("Replacement rules"), value: review.replacementCount.formatted())
                    LabeledContent(backupText("Saved credentials"),
                                   value: review.preservesCredentials ? "保留本机密钥" : review.credentialCount.formatted())
                }
            }.formStyle(.grouped)
            HStack {
                Button(backupText("Back"), action: model.clearReview)
                Spacer()
                Button(backupText("Use this backup…")) { confirmationDialog = .restore }.buttonStyle(.borderedProminent)
            }.padding()
        }
    }

    private var pendingView: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(backupText("Restore prepared"), systemImage: "checkmark.circle").font(.headline)
            Text(backupText("Quit and reopen this copy of VoiceInk to apply the backup. Changes made before reopening will be replaced."))
            HStack {
                Button(backupText("Discard prepared restore"), action: model.discardRestore)
                Button(backupText("Quit VoiceInk")) { NSApp.terminate(nil) }.buttonStyle(.borderedProminent)
            }
            Spacer()
        }.padding()
    }

    private var statusBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack {
                if model.busy { ProgressView().controlSize(.small) }
                Text(model.status).font(.callout).foregroundStyle(model.failed ? .red : .primary)
                    .textSelection(.enabled).lineLimit(3)
                Spacer()
                if model.busy { Button(backupText("Cancel"), action: model.cancel) }
            }
            if model.busy, let meter = model.progress {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    let total = meter.totalUnitCount
                    if total > 0 {
                        let done = min(meter.completedUnitCount, total)
                        HStack {
                            ProgressView(value: Double(done), total: Double(total))
                            Text("\(BackupFiles.format(done)) / \(BackupFiles.format(total))")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    } else if meter.completedUnitCount > 0 {
                        Text(BackupFiles.format(meter.completedUnitCount)).font(.caption.monospacedDigit())
                    }
                }
            }
        }.padding([.horizontal, .bottom], 12)
    }

    private func credentials(_ need: BackupVault.Need, listing: Bool = false, preview: Bool = false)
        async throws -> (login: BackupServerLogin, password: String) {
        let current = login
        guard vaultActive else { return (current, password) }
        let result = try await model.vaultSecrets(need, login: current, reference: vaultReference,
                                                  listing: listing, preview: preview)
        return (BackupServerLogin(address: current.address, username: current.username, password: result.login),
                result.backup)
    }

    private func create() {
        guard let saveChanges else { return }
        let target = useWebDAV ? nil : saveURL(name: WebDAVBackupClient.name(encrypted: encrypted))
        guard useWebDAV || target != nil else { return }
        model.run {
            defer { clearPasswords() }
            let access = try await credentials(target != nil ? .encryptedLocal : (encrypted ? .encryptedRemote : .server))
            let destination = target.map(FullBackupPanelModel.Destination.local) ?? .webDAV(access.login)
            try await model.create(destination, password: encrypted ? access.password : nil, saveChanges: saveChanges)
        }
    }

    private func inspect() {
        model.run {
            defer { clearPasswords(); model.vaultSession.clear() }
            let access = try await credentials(!useWebDAV ? .encryptedLocal : (needsPassword ? .encryptedRemote : .server),
                                               preview: true)
            let source: FullBackupPanelModel.Source
            if useWebDAV, let selectedEntry { source = .webDAV(selectedEntry, access.login) }
            else if !useWebDAV, let local { source = .local(local) }
            else { return }
            try await model.inspect(source, password: access.password)
        }
    }

    private func saveURL(name: String) -> URL? {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [name.hasSuffix(".vibak") ? UTType(filenameExtension: "vibak") ?? .data : .zip]
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func chooseLocal() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip, UTType(filenameExtension: "vibak") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            localEncrypted = try BackupEncryption.isEncrypted(url)
            local = url
        } catch { model.report(error) }
    }

    private func connectionChanged() { loginPassword = ""; remote = ""; model.clearListing() }
    private func clearPasswords() { password = ""; confirmation = ""; loginPassword = "" }
    private func resetInputs() { clearPasswords(); settingUpVault = false; remote = ""; model.clearListing() }
}
