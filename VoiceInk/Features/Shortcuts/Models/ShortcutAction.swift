import Carbon.HIToolbox
import Foundation

enum ShortcutAction: Hashable, Sendable {
    case primaryRecording
    case secondaryRecording
    case pasteLastTranscription
    case pasteLastEnhancement
    case retryLastTranscription
    case cancelRecorder
    case splitInstruction
    case openQuickHistory
    case quickAddToDictionary
    case mode(UUID)
    case recorderPanelEscape
    case recorderPanelReturn
    case recorderPanelMode(Int)
    case recorderPanelSwitchMode(UUID)

    static let defaultSplitInstructionShortcut = Shortcut.key(
        keyCode: UInt16(kVK_ANSI_I),
        modifierFlags: [.option]
    )

    /// Display, validation and the recorder all use the same order. The tenth key is 0.
    static let recordingModeShortcuts: [Shortcut] = [
        kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
        kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0,
    ].map { .key(keyCode: UInt16($0), modifierFlags: [.option]) }

    static func recordingModeShortcut(at index: Int) -> Shortcut? {
        recordingModeShortcuts.indices.contains(index) ? recordingModeShortcuts[index] : nil
    }

    static func effectiveSplitInstructionShortcut() -> Shortcut? {
        if let stored = ShortcutStore.shortcut(for: .splitInstruction) {
            return stored
        }
        guard !ShortcutStore.isShortcutCleared(for: .splitInstruction) else {
            return nil
        }
        let otherActions = legacyKeyboardShortcutActions.filter { $0 != .splitInstruction }
            + ModeManager.shared.enabledConfigurations.map { .mode($0.id) }
        return otherActions.contains { ShortcutStore.shortcut(for: $0)?.conflicts(with: defaultSplitInstructionShortcut) == true }
            ? nil : defaultSplitInstructionShortcut
    }

    var userDefaultsKey: String {
        "Shortcut_\(storageName)"
    }

    var isStored: Bool {
        switch self {
        case .recorderPanelEscape, .recorderPanelReturn, .recorderPanelMode, .recorderPanelSwitchMode:
            return false
        default:
            return true
        }
    }

    var storageName: String {
        switch self {
        case .primaryRecording:
            return "primaryRecording"
        case .secondaryRecording:
            return "secondaryRecording"
        case .pasteLastTranscription:
            return "pasteLastTranscription"
        case .pasteLastEnhancement:
            return "pasteLastEnhancement"
        case .retryLastTranscription:
            return "retryLastTranscription"
        case .cancelRecorder:
            return "cancelRecorder"
        case .splitInstruction:
            return "splitInstruction"
        case .openQuickHistory:
            return "openHistoryWindow"
        case .quickAddToDictionary:
            return "quickAddToDictionary"
        case .mode(let id):
            return "mode_\(id.uuidString)"
        case .recorderPanelEscape:
            return "recorderPanelEscape"
        case .recorderPanelReturn:
            return "recorderPanelReturn"
        case .recorderPanelMode(let index):
            return "recorderPanelMode_\(index)"
        case .recorderPanelSwitchMode(let id):
            return "recorderPanelSwitchMode_\(id.uuidString)"
        }
    }

    var displayName: String {
        switch self {
        case .primaryRecording:
            return String(localized: "Primary Shortcut")
        case .secondaryRecording:
            return String(localized: "Secondary Shortcut")
        case .pasteLastTranscription:
            return String(localized: "Paste Last Transcription")
        case .pasteLastEnhancement:
            return String(localized: "Paste Last Enhanced Transcription")
        case .retryLastTranscription:
            return String(localized: "Retry Last Transcription")
        case .cancelRecorder:
            return String(localized: "Cancel Recording")
        case .splitInstruction:
            return "指令切分"
        case .openQuickHistory:
            return String(localized: "Open Quick History")
        case .quickAddToDictionary:
            return String(localized: "Quick Add to Dictionary")
        case .mode(let id), .recorderPanelSwitchMode(let id):
            if let config = ModeManager.shared.getConfiguration(with: id) {
                return String(format: String(localized: "%@ Mode"), config.name)
            }

            if let template = StarterModeCatalog.templates.first(where: { $0.id == id }) {
                return String(format: String(localized: "%@ Mode"), template.name)
            }

            return String(localized: "Mode")
        case .recorderPanelEscape:
            return String(localized: "Recorder Cancel")
        case .recorderPanelReturn:
            return String(localized: "Auto Send")
        case .recorderPanelMode(let index):
            return String(format: String(localized: "Select Mode %@"), Self.displayNumber(forRecorderPanelIndex: index))
        }
    }

    static let globalUtilityActions: [Self] = [
        .pasteLastTranscription,
        .pasteLastEnhancement,
        .retryLastTranscription,
        .openQuickHistory,
        .quickAddToDictionary,
    ]

    static let recorderPanelStoredActions: [Self] = [
        .cancelRecorder,
        .splitInstruction,
    ]

    static let legacyKeyboardShortcutActions: [Self] = [
        .primaryRecording,
        .secondaryRecording,
        .pasteLastTranscription,
        .pasteLastEnhancement,
        .retryLastTranscription,
        .cancelRecorder,
        .splitInstruction,
        .openQuickHistory,
        .quickAddToDictionary,
    ]

    private static func displayNumber(forRecorderPanelIndex index: Int) -> String {
        index == 9 ? "10" : "\(index + 1)"
    }
}
