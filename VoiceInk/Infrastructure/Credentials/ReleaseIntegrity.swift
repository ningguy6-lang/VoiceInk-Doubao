// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation
import Security

/// A locally-issued certificate has no Apple Team ID. Keep hardened runtime
/// and check the actual embedded components before unlocking any user data.
enum ReleaseIntegrity {
    static func verify(_ bundle: Bundle = .main) throws {
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        var code: SecStaticCode?
        var metadata: CFDictionary?
        guard let frameworks = bundle.privateFrameworksURL,
              SecStaticCodeCreateWithPath(bundle.bundleURL as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, flags, &metadata) == errSecSuccess,
              let info = metadata as? [String: Any],
              let cert = (info[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first,
              let options = info[kSecCodeInfoFlags as String] as? NSNumber,
              options.uint32Value & 0x10000 != 0,
              let rights = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
              rights["com.apple.security.get-task-allow"] as? Bool != true,
              rights["com.apple.security.cs.allow-dyld-environment-variables"] as? Bool != true,
              SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess
        else { throw CredentialProtectionError.integrity }

        // macOS certificate requirement syntax identifies certificates by SHA-1.
        // This identifier is not a key derivation or a file hash.
        let fingerprint = Insecure.SHA1.hash(data: SecCertificateCopyData(cert) as Data)
            .map { String(format: "%02x", $0) }.joined()
        for (name, identifier) in [
            ("whisper", "org.ggml.whisper"), ("CTranscribe", "com.transcribe.CTranscribe"),
            ("MediaRemoteAdapter", "mediaremote-adapter.MediaRemoteAdapter")
        ] {
            let url = frameworks.appendingPathComponent(name + ".framework")
            guard CodeIdentity.valid(url, rule: "identifier \"\(identifier)\" and certificate leaf = H\"\(fingerprint)\"") else {
                throw CredentialProtectionError.integrity
            }
        }
    }
}
