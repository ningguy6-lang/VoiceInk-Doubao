// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The defaults and backup wire format stays a JSON array of full ModeConfig
/// objects. Only reuse rows with identical metadata and the same script state.
/// ModeConfig.== compares identity only, which is insufficient for persistence.
struct ModeConfigurationStore {
    static let key = "modeConfigurationsV2"
    private static let cacheLimit = 1_048_576

    private struct Row {
        let metadata: Data
        let command: ModeCustomCommand?
        let library: VoiceActionLibrary?
        let bytes: Data
    }

    private var rows: [UUID: Row] = [:]

    func decode(_ data: Data) throws -> [ModeConfig] {
        try JSONDecoder().decode([ModeConfig].self, from: data)
    }

    mutating func save(_ modes: [ModeConfig], defaults: UserDefaults = .standard) throws {
        defaults.set(try archive(modes), forKey: Self.key)
    }

    mutating func archive(_ modes: [ModeConfig]) throws -> Data {
        let encoder = JSONEncoder()
        let metadataEncoder = JSONEncoder()
        metadataEncoder.outputFormatting = .sortedKeys
        var next: [UUID: Row] = [:]
        var budget = Self.cacheLimit
        var data = Data("[".utf8)
        for (index, mode) in modes.enumerated() {
            if index > 0 { data.append(UInt8(ascii: ",")) }
            guard mode.actionLibrary != nil || mode.customCommand != nil else {
                data.append(try encoder.encode(mode))
                continue
            }
            var header = mode
            header.actionLibrary = nil
            header.customCommand = nil
            let metadata = try metadataEncoder.encode(header)
            let row: Row
            if let old = rows[mode.id], old.metadata == metadata,
               old.library == mode.actionLibrary, old.command == mode.customCommand {
                row = old
            } else {
                row = Row(metadata: metadata, command: mode.customCommand,
                          library: mode.actionLibrary, bytes: try encoder.encode(mode))
            }
            data.append(row.bytes)
            let cost = row.bytes.count + row.metadata.count
            if cost <= budget {
                budget -= cost
                next[mode.id] = row
            }
        }
        data.append(UInt8(ascii: "]"))
        rows = next
        return data
    }
}
