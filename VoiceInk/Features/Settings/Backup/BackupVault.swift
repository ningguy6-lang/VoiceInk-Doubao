// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation

/// A backup password never enters the launch-time credential cache.
struct BackupVault {
    struct Secrets: Sendable {
        var login = ""
        var backup = ""
    }

    enum Need {
        case server, encryptedRemote, encryptedLocal

        var fields: [String] {
            switch self {
            case .server: ["webdavURL", "webdavUsername", "webdavPassword"]
            case .encryptedRemote: ["webdavURL", "webdavUsername", "webdavPassword", "backupPassword"]
            case .encryptedLocal: ["backupPassword"]
            }
        }
    }

    static let title = "VoiceInk 备份"
    static let referencePreference = "VoiceInk.security.backupReference"
    var client = OnePasswordClient.live

    private struct Field: Codable {
        let label: String
        let type: String?
        let value: String
    }

    private struct Template: Encodable {
        let title = BackupVault.title
        let category = "SECURE_NOTE"
        let fields: [Field]
    }

    private func directory(_ login: BackupServerLogin) throws -> String {
        guard let url = WebDAVBackupClient.directoryURL(login.address), url.scheme?.lowercased() == "https",
              !login.username.isEmpty, !login.username.contains(":") else {
            throw CredentialProtectionError.wrongDestination
        }
        return url.absoluteString
    }

    /// First-use setup only. Pass the entire template through a private pipe,
    /// never by command-line assignment or a temporary file.
    func create(login: BackupServerLogin, backupPassword: String) async throws -> String {
        guard !login.password.isEmpty else { throw CredentialProtectionError.invalidItem }
        let secret = backupPassword.isEmpty
            ? SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
            : backupPassword
        let template = Template(fields: [
            Field(label: "webdavURL", type: "STRING", value: try directory(login)),
            Field(label: "webdavUsername", type: "STRING", value: login.username),
            Field(label: "webdavPassword", type: "CONCEALED", value: login.password),
            Field(label: "backupPassword", type: "CONCEALED", value: secret)
        ])
        let input = String(decoding: try JSONEncoder().encode(template), as: UTF8.self)
        let result = try await client.transport(["item", "create", "-", "--format=json"], input)
        guard let item = try? JSONDecoder().decode(OnePasswordClient.Item.self, from: Data(result.utf8)) else {
            throw CredentialProtectionError.invalidItem
        }
        let id = try item.reference
        return id.vault + "/" + id.item
    }

    func fetch(_ need: Need, reference: String, login: BackupServerLogin) async throws -> Secrets {
        let expectedURL = need == .encryptedLocal ? nil : try directory(login)
        var arguments = ["item", "get"]
        if reference.isEmpty {
            arguments.append(Self.title)
        } else {
            let parts = reference.components(separatedBy: "/")
            guard parts.count == 2 else { throw CredentialProtectionError.invalidItem }
            let id = try OnePasswordItemID(vault: parts[0], item: parts[1])
            arguments += [id.item, "--vault", id.vault]
        }
        arguments += ["--fields", need.fields.map { "label=" + $0 }.joined(separator: ","), "--format=json", "--reveal"]
        let result = try await client.transport(arguments, nil)
        try Task.checkCancellation()
        let data = Data(result.utf8)
        let decoder = JSONDecoder()
        // With just one field CLI versions may return a single object.
        var fields = (try? decoder.decode([Field].self, from: data)) ?? []
        if fields.isEmpty, let single = try? decoder.decode(Field.self, from: data) { fields = [single] }
        guard fields.count == need.fields.count, Set(fields.map(\.label)) == Set(need.fields) else {
            throw CredentialProtectionError.invalidItem
        }
        func value(_ label: String) throws -> String {
            guard let field = fields.first(where: { $0.label == label }), !field.value.isEmpty else {
                throw CredentialProtectionError.invalidItem
            }
            return field.value
        }
        if let expectedURL {
            guard try value("webdavURL").utf8.elementsEqual(expectedURL.utf8),
                  try value("webdavUsername").utf8.elementsEqual(login.username.utf8) else {
                throw CredentialProtectionError.wrongDestination
            }
        }
        return Secrets(login: need == .encryptedLocal ? "" : try value("webdavPassword"),
                       backup: need == .server ? "" : try value("backupPassword"))
    }
}

/// Listing and inspecting are consecutive steps in the same remote restore.
/// Consume the lease on the first preview. Never reuse it for a later upload.
@MainActor
final class BackupVaultSession {
    private let vault: BackupVault
    private var listed: (account: [String], secrets: BackupVault.Secrets, deadline: ContinuousClock.Instant)?
    private var expiration: Task<Void, Never>?

    init(vault: BackupVault = BackupVault()) { self.vault = vault }

    func clear() {
        expiration?.cancel()
        expiration = nil
        listed = nil
    }

    func access(_ need: BackupVault.Need, login: BackupServerLogin, reference: String,
                listing: Bool = false, preview: Bool = false) async throws -> BackupVault.Secrets {
        let account = [login.address, login.username, reference]
        let reusable = listed
        clear()
        if preview, need != .encryptedLocal, let reusable,
           reusable.account == account, reusable.deadline > .now { return reusable.secrets }
        let pair = try await vault.fetch(need, reference: reference, login: login)
        try Task.checkCancellation()
        if listing {
            listed = (account, pair, .now.advanced(by: .seconds(300)))
            expiration = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                self?.clear()
            }
        }
        return pair
    }
}
