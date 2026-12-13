// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Security

/// No shell resolution, login tokens, clipboard, or credential-bearing arguments.
/// The injected transport makes tests independent of a real 1Password account.
struct OnePasswordClient: Sendable {
    typealias Transport = @Sendable ([String], String?) async throws -> String
    let transport: Transport
    static let live = OnePasswordClient { arguments, input in
        let executable = try await trustedExecutable()
        var environment = ShellCommandEnvironment.systemEnvironment()
        environment["OP_BIOMETRIC_UNLOCK_ENABLED"] = "true"
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        let fixedEnvironment = environment
        let command = CommandProcess(
            executable: executable, arguments: arguments + ["--cache=false"],
            directory: URL(fileURLWithPath: "/", isDirectory: true), input: input,
            environment: { fixedEnvironment }
        )
        do {
            return try await command.run(timeout: 90).stdout
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Neither subprocess output nor diagnostics may reach notifications or logs.
            throw CredentialProtectionError.authorization
        }
    }

    @concurrent static func trustedExecutable() async throws -> URL {
        let paths = ["/usr/local/bin/op", "/opt/homebrew/bin/op", "/Applications/1Password.app/Contents/MacOS/op"]
        let urls = paths.filter { FileManager.default.isExecutableFile(atPath: $0) }
        guard !urls.isEmpty else { throw CredentialProtectionError.setup }
        let rule = #"anchor apple generic and identifier "com.1password.op" and certificate leaf[subject.OU] = "2BUA8C4S2C""#
        for path in urls {
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            if CodeIdentity.valid(url, rule: rule) { return url }
        }
        throw CredentialProtectionError.invalidProgram
    }

    struct Item: Decodable {
        struct Vault: Decodable { let id: String }
        let id: String
        let vault: Vault

        var reference: OnePasswordItemID {
            get throws { try .init(vault: vault.id, item: id) }
        }
    }

    func createMaster() async throws -> OnePasswordItemID {
        let reply = try await transport([
            "item", "create", "--category=Password", "--generate-password=letters,digits,56",
            "--title=VoiceInk 主密钥", "--format=json"
        ], nil)
        guard let item = try? JSONDecoder().decode(Item.self, from: Data(reply.utf8)) else {
            throw CredentialProtectionError.invalidItem
        }
        return try item.reference
    }

    func unlock(_ reference: OnePasswordItemID) async throws -> LocalCredentialCipher {
        let secret = try await transport([
            "read", "op://\(reference.vault)/\(reference.item)/password", "--no-newline"
        ], nil)
        return try LocalCredentialCipher(reference: reference, secret: secret)
    }
}

enum CodeIdentity {
    static func valid(_ url: URL, rule: String) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: 0)
        guard SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, flags, &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
