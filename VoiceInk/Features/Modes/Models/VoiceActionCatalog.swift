// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A library and its unedited copies share this cache. Changing an action
/// replaces the cache, so pending requests keep their own unambiguous indices.
/// No transcripts, model replies, clocks or command output are cached.
final class VoiceActionCatalog: @unchecked Sendable {
    private struct Entry: Encodable {
        let id: String
        let name: String
        let purpose: String?
        let fields: [ScriptParameterField]?
    }

    private let validationLock = NSLock()
    private let encodingLock = NSLock()
    private var checked: (enabled: [VoiceAction], problem: String?)?
    private var encoded: String?

    func inspect(_ library: VoiceActionLibrary) -> (enabled: [VoiceAction], problem: String?) {
        validationLock.withLock {
            if let checked { return checked }
            let result = (library.actions.filter(\.enabled), library.validateActions())
            checked = result
            return result
        }
    }

    func modelDirectory() throws -> String {
        try encodingLock.withLock {
            if let encoded { return encoded }
            guard let (actions, problem) = validationLock.withLock({ checked }), problem == nil else {
                throw ScriptParameterError("动作库尚未通过校验。")
            }
            // A uniform library can describe its fields once, without
            // introducing cross-references or changing any request-local ID.
            let first = actions.first?.schema?.fields ?? []
            let shared = actions.count >= 3 && actions.allSatisfy { ($0.schema?.fields ?? []) == first }
            let entries = actions.enumerated().map { offset, action in
                Entry(id: "a\(offset)", name: action.name, purpose: action.detail.isEmpty ? nil : action.detail,
                      fields: shared ? nil : (action.schema?.fields ?? []))
            }
            let encoder = JSONEncoder()
            var result = ""
            if shared {
                let fields = String(decoding: try encoder.encode(first), as: UTF8.self)
                result = "（以下所有动作共用 fields=\(fields)）\n"
            }
            result += String(decoding: try encoder.encode(entries), as: UTF8.self)
            encoded = result
            return result
        }
    }
}
