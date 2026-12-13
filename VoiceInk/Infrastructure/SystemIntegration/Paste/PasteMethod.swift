import Foundation

enum PasteMethod: String, CaseIterable, Identifiable {
    case directTyping
    case remoteTyping

    static let userDefaultsKey = "pasteMethod"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .directTyping: return String(localized: "Direct Typing")
        case .remoteTyping: return String(localized: "Remote Desktop Typing")
        }
    }

    static func current(in defaults: UserDefaults = .standard) -> PasteMethod {
        defaults.string(forKey: userDefaultsKey).flatMap(Self.init(rawValue:)) ?? .directTyping
    }

    static func setCurrent(_ method: PasteMethod, in defaults: UserDefaults = .standard) {
        defaults.set(method.rawValue, forKey: userDefaultsKey)
    }

    static func migrateLegacyUserDefaultIfNeeded(in defaults: UserDefaults = .standard) {
        let method = current(in: defaults)
        if defaults.string(forKey: userDefaultsKey) != method.rawValue {
            setCurrent(method, in: defaults)
        }
        for key in ["useAppleScriptPaste", "restoreClipboardAfterPaste", "clipboardRestoreDelay",
                    "useClipboardContext", "useScreenCapture", "useScreenCaptureContext", "onboardingRequestedScreenRecording"]
            where defaults.object(forKey: key) != nil {
            defaults.removeObject(forKey: key)
        }
    }
}
