// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Waiting for user input is not evidence that the child is stuck. Only an
/// explicit custom timeout supplies a deadline to the subprocess.
struct CommandTimeLimit: Codable, Equatable, Sendable {
    enum Mode: String, Codable, CaseIterable, Sendable {
        case automatic, custom, unlimited

        var title: String {
            switch self {
            case .automatic: "自动"
            case .custom: "自定义超时"
            case .unlimited: "不限时间"
            }
        }
    }

    static let range = 1...86_400
    var mode: Mode
    private(set) var seconds: Int

    init(mode: Mode = .automatic, seconds: Int = 60) {
        self.mode = mode
        self.seconds = min(max(seconds, Self.range.lowerBound), Self.range.upperBound)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(mode: try values.decode(Mode.self, forKey: .mode), seconds: try values.decode(Int.self, forKey: .seconds))
    }

    var timeout: TimeInterval? { mode == .custom ? TimeInterval(seconds) : nil }

    func reminderDelay(for source: CustomCommandSourceKind) -> Int? {
        guard mode == .automatic else { return nil }
        return source == .appleShortcut ? 30 : 15
    }
}

/// The editor keeps all three destinations when switching tabs. Store their
/// timing choices alongside the command, including for individual AI actions.
struct CommandTimeLimits: Codable, Equatable, Sendable {
    var appleShortcut = CommandTimeLimit(seconds: 30)
    var scriptFile = CommandTimeLimit(seconds: 15)
    var inlineScript = CommandTimeLimit(seconds: 15)

    subscript(source: CustomCommandSourceKind) -> CommandTimeLimit {
        get {
            switch source {
            case .appleShortcut: appleShortcut
            case .scriptFile: scriptFile
            case .inlineScript: inlineScript
            }
        }
        set {
            switch source {
            case .appleShortcut: appleShortcut = newValue
            case .scriptFile: scriptFile = newValue
            case .inlineScript: inlineScript = newValue
            }
        }
    }
}
