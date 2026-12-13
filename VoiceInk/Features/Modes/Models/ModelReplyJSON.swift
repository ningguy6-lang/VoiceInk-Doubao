// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Only the two response shapes used for actions are accepted. Dictionary
/// decoders collapse duplicate keys before validation, including escaped aliases.
/// Consume members individually and let Foundation unescape each JSON string.
struct ModelReplyJSON {
    typealias Fields = [String: String?]
    static let malformed = ScriptParameterError("AI 返回的参数格式不正确，未运行。请重试或切换模型。")
    private var bytes: ArraySlice<UInt8>
    private let decoder = JSONDecoder()

    init(_ response: String) throws {
        guard response.utf8.count <= 48_000 else { throw Self.malformed }
        var json = response.trimmingCharacters(in: .whitespacesAndNewlines)
        let fence = String(repeating: "\u{60}", count: 3)
        if json.hasPrefix(fence), json.hasSuffix(fence), let newline = json.firstIndex(of: "\n"),
           [fence, fence + "json"].contains(json[..<newline].lowercased()) {
            json = String(json[json.index(after: newline)...].dropLast(3))
        }
        bytes = Array(json.utf8)[...]
    }

    mutating func selection() throws -> (token: String, fields: Fields) {
        var token: String?
        var fields: Fields?
        try require(ascii: "{")
        repeat {
            let key = try string()
            try require(ascii: ":")
            switch key {
            case "action" where token == nil:
                if takeNull() { throw ScriptParameterError("没有匹配到唯一动作，请换一种说法。未执行任何操作。") }
                token = try string()
            case "values" where fields == nil:
                fields = try object()
            default:
                throw Self.malformed
            }
        } while take(ascii: ",")
        try require(ascii: "}")
        try finish()
        guard let token, let fields else { throw Self.malformed }
        return (token, fields)
    }

    mutating func parameters() throws -> Fields {
        let result = try object()
        try finish()
        guard !result.isEmpty else { throw Self.malformed }
        return result
    }

    private mutating func object() throws -> Fields {
        try require(ascii: "{")
        var result = Fields()
        if take(ascii: "}") { return result }
        repeat {
            let key = try string()
            guard result.count < ScriptParameterSchema.limit, !result.keys.contains(key) else { throw Self.malformed }
            try require(ascii: ":")
            let value = takeNull() ? nil : try string()
            result.updateValue(value, forKey: key)
        } while take(ascii: ",")
        try require(ascii: "}")
        return result
    }

    private mutating func string() throws -> String {
        skipWhitespace()
        let remaining = bytes
        guard bytes.popFirst() == UInt8(ascii: "\"") else { throw Self.malformed }
        while let byte = bytes.popFirst() {
            if byte == UInt8(ascii: "\\") {
                guard bytes.popFirst() != nil else { throw Self.malformed }
            } else if byte == UInt8(ascii: "\"") {
                let token = remaining[..<bytes.startIndex]
                guard let decoded = try? decoder.decode(String.self, from: Data(token)) else { throw Self.malformed }
                return decoded
            }
        }
        throw Self.malformed
    }

    private mutating func skipWhitespace() {
        while let byte = bytes.first, byte == 32 || byte == 9 || byte == 10 || byte == 13 { bytes.removeFirst() }
    }

    private mutating func take(ascii: Unicode.Scalar) -> Bool {
        skipWhitespace()
        guard bytes.first == UInt8(ascii: ascii) else { return false }
        bytes.removeFirst()
        return true
    }

    private mutating func takeNull() -> Bool {
        skipWhitespace()
        guard bytes.starts(with: "null".utf8) else { return false }
        bytes.removeFirst(4)
        return true
    }

    private mutating func require(ascii: Unicode.Scalar) throws {
        guard take(ascii: ascii) else { throw Self.malformed }
    }

    private mutating func finish() throws {
        skipWhitespace()
        guard bytes.isEmpty else { throw Self.malformed }
    }
}
