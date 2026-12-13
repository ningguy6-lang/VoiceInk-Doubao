// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Store large, compressible snippets compactly while browsing a library.
/// Only compress trusted in-memory bytes, never decompress from an archive.
/// Editing, execution, backups and legacy readers all see the original UTF-8.
struct InlineScriptSource: Equatable {
    private enum Storage {
        case plain(String)
        case compressed(Data, size: Int)
    }

    private let storage: Storage
    let isConfigured: Bool

    init(_ value: String, compact: Bool = false) {
        isConfigured = value.rangeOfCharacter(from: .whitespacesAndNewlines.inverted) != nil
        let count = value.utf8.count
        if compact, count >= 16_384,
           let packed = try? (Data(value.utf8) as NSData).compressed(using: .lzfse) as Data,
           packed.count < count - count / 4 {
            storage = .compressed(packed, size: count)
        } else {
            storage = .plain(value)
        }
    }

    var byteCount: Int {
        switch storage {
        case .plain(let text): text.utf8.count
        case .compressed(_, let size): size
        }
    }

    var residentBytes: Int {
        switch storage {
        case .plain(let text): text.utf8.count
        case .compressed(let data, _): data.count
        }
    }

    func text() throws -> String {
        switch storage {
        case .plain(let text): return text
        case .compressed(let data, let size):
            let bytes = try (data as NSData).decompressed(using: .lzfse) as Data
            guard bytes.count == size, let source = String(data: bytes, encoding: .utf8) else {
                throw ScriptParameterError("未能读取完整的内联脚本，已停止。")
            }
            return source
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.byteCount == rhs.byteCount else { return false }
        if case .compressed(let left, _) = lhs.storage, case .compressed(let right, _) = rhs.storage {
            return left == right
        }
        guard let left = try? lhs.text(), let right = try? rhs.text() else { return false }
        return left.utf8.elementsEqual(right.utf8)
    }
}
