import AppKit

@MainActor
enum CursorPaster {
    enum PasteResult: Equatable {
        case commandPosted
        case commandNotPosted
        case commandPartiallyPosted
        case interrupted

        /// Never touch the pasteboard on a successful, stale, cancelled or partial delivery.
        func copyIfFailed(
            transcription: String?, enabled: Bool, isCurrent: Bool, write: (String) -> Bool
        ) -> Bool {
            guard self == .commandNotPosted, enabled, isCurrent, !Task.isCancelled,
                let transcription, !transcription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return false }
            return write(transcription)
        }
    }

    struct PasteOutcome {
        let result: PasteResult
        var autoLearnGeneration: UInt64?
        var targetPID: pid_t?
        var requestID: UUID?

        @MainActor var canSend: Bool {
            result == .commandPosted && requestID != nil && targetPID != nil
                && targetPID == CursorPaster.frontmostPID && requestID == CursorPaster.latestRequestID
        }
    }

    private static var latestRequestID: UUID?
    private static var pasteExecutionTask: Task<Void, Never>?
    private static let textContextReader = PasteTextContextReader()
    private static var frontmostPID: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    static func pasteAtCursor(_ text: String) {
        startPasteAtCursor(text)
    }

    /// Only live transcription delivery supplies the original (un-padded) failure text.
    @discardableResult
    static func startPasteAtCursor(
        _ text: String, sendKey: FinishAndSendKey = .none, transcriptionOnFailure: String? = nil,
        targetCheck: (@MainActor () async -> Bool)? = nil
    ) -> Task<PasteOutcome, Never> {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Task { PasteOutcome(result: .interrupted) }
        }
        let requestID = UUID()
        latestRequestID = requestID
        let previous = pasteExecutionTask
        let target = NSApp.isActive ? nil : frontmostPID
        let task = Task { @MainActor in
            await previous?.value
            return await performPasteSession(
                text, sendKey: sendKey, requestID: requestID,
                target: target, transcriptionOnFailure: transcriptionOnFailure, targetCheck: targetCheck
            )
        }
        pasteExecutionTask = Task { _ = await task.value }
        return task
    }

    private static func performPasteSession(
        _ text: String, sendKey: FinishAndSendKey, requestID: UUID,
        target: pid_t?, transcriptionOnFailure: String?, targetCheck: (@MainActor () async -> Bool)?
    ) async -> PasteOutcome {
        let method = PasteMethod.current()
        // Allow a dismissed panel to give focus back to the previous application.
        if target == nil {
            try? await Task.sleep(for: .milliseconds(120))
        } else if method == .remoteTyping {
            try? await Task.sleep(for: .milliseconds(15))
        }
        let pid = target ?? frontmostPID
        func isCurrent() -> Bool {
            !Task.isCancelled && latestRequestID == requestID && frontmostPID == pid
        }
        func canType() async -> Bool {
            guard isCurrent() else { return false }
            if let targetCheck, !(await targetCheck()) { return false }
            return isCurrent()
        }
        guard await canType() else { return PasteOutcome(result: .interrupted) }
        let hasPermission = ControlPermission.isGranted
        var typed = DirectTextTyper.normalizedText(text)
        var result = PasteResult.commandNotPosted
        if let pid, hasPermission {
            if targetCheck == nil, UserDefaults.standard.bool(forKey: SmartPunctuation.settingsKey),
                let snapshot = await textContextReader.read(processID: pid), isCurrent() {
                let adjusted = SmartPunctuation.adjusted(typed, context: snapshot.context)
                if adjusted != typed, let current = await textContextReader.read(processID: pid),
                    PasteTextContextReader.matches(snapshot, current) {
                    typed = adjusted
                }
            }
            guard isCurrent() else { return PasteOutcome(result: .interrupted) }
            switch method {
            case .directTyping:
                switch await DirectTextTyper.type(typed, isTargetCurrent: canType) {
                case .posted: result = .commandPosted
                case .notPosted: result = .commandNotPosted
                case .partiallyPosted: result = .commandPartiallyPosted
                }
            case .remoteTyping:
                if let prepared = RemoteTextTyper.textForTyping(typed) {
                    typed = prepared
                    switch await RemoteTextTyper.type(typed, sendKey: sendKey, isTargetCurrent: canType) {
                    case .posted: result = .commandPosted
                    case .notPosted, .unsupportedCharacters: result = .commandNotPosted
                    case .partiallyPosted: result = .commandPartiallyPosted
                    }
                }
            }
        }
        guard isCurrent() else { return PasteOutcome(result: .interrupted) }
        var outcome = PasteOutcome(result: result, targetPID: pid, requestID: requestID)
        switch result {
        case .commandPosted:
            if targetCheck == nil, AutoLearnSettings.isEnabled {
                outcome.autoLearnGeneration = await AutoLearnService.shared.pasteDidFinish(
                    text: typed, processID: pid, commandPosted: true
                )
            }
        case .commandNotPosted:
            if targetCheck != nil { break }
            let copied = result.copyIfFailed(
                transcription: transcriptionOnFailure, enabled: UserDefaults.standard.bool(forKey: "keepFailedPaste"),
                isCurrent: isCurrent(), write: ClipboardManager.copyFailedTranscription
            )
            let message = copied ? "未能键入，转写结果已复制到本机剪贴板" : "未能键入，请检查输入位置和键入方式"
            if hasPermission {
                NotificationManager.shared.showNotification(title: message, type: .warning, duration: 5)
            } else {
                NotificationManager.shared.showNotification(
                    title: message + "。请允许 VoiceInk 使用" + ControlPermission.settingsName + "。",
                    type: .error, duration: 7,
                    actionButton: (String(localized: "Open Settings"), ControlPermission.openSettings)
                )
            }
        case .commandPartiallyPosted:
            NotificationManager.shared.showNotification(
                title: "键入中断，请检查输入框。已暂停自动发送。", type: .warning, duration: 5
            )
        case .interrupted:
            break
        }
        return outcome
    }

    // MARK: - Send Key

    static func performSendKey(_ key: FinishAndSendKey) {
        guard key.isEnabled else { return }
        guard ControlPermission.isGranted else { return }

        let source = CGEventSource(stateID: .privateState)
        let enterDown = CGEvent(keyboardEventSource: source, virtualKey: 0x24, keyDown: true)
        let enterUp = CGEvent(keyboardEventSource: source, virtualKey: 0x24, keyDown: false)

        switch key {
        case .none: return
        case .enter: break
        case .shiftEnter:
            enterDown?.flags = .maskShift
            enterUp?.flags = .maskShift
        case .commandEnter:
            enterDown?.flags = .maskCommand
            enterUp?.flags = .maskCommand
        }

        enterDown?.post(tap: .cghidEventTap)
        enterUp?.post(tap: .cghidEventTap)
    }
}
