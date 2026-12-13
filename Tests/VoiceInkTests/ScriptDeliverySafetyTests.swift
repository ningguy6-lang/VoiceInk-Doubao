// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Testing
@testable import VoiceInk

@MainActor
struct ScriptDeliverySafetyTests {
    @Test func skipSelectionUntilTheFinalModeAllowsItAndDropRevokedReads() async {
        var mode = ModeConfig(name: "编辑", isAIEnhancementEnabled: true, useSelectedTextContext: true)
        var latest = mode
        var pid: pid_t = 0
        let context = RecordingSelectionContext(frontmost: { pid })
        var reads = 0
        func read() async -> String? {
            let configuration = EnhancementRuntimeConfiguration(
                mode: mode, isEnabled: true, prompt: nil, provider: nil, modelName: nil, useSelectedTextContext: true
            )
            return await context.readIfAllowed(
                configuration: configuration, output: ModeRuntimeResolver.outputConfiguration(mode: mode),
                latest: { _ in latest }, read: { reads += 1; return "授权选区" }
            )
        }
        #expect(await read() == "授权选区")
        latest.useSelectedTextContext = false
        #expect(await read() == nil)
        mode.selectedAIProvider = "explicit-provider"
        latest = mode
        #expect(await read() == nil)
        mode.selectedAIProvider = nil
        mode.selectedAIModel = "explicit-model"
        latest = mode
        #expect(await read() == nil)
        mode.selectedAIModel = nil
        latest = mode
        pid = 42
        #expect(await read() == nil)
        pid = 0
        mode.outputMode = .customCommand
        mode.actionLibrary = .init()
        latest = mode
        #expect(await read() == nil)
        mode.actionLibrary = nil
        mode.customCommand = .init(command: "echo", parameterSchema: .reminder)
        latest = mode
        #expect(await read() == nil)
        #expect(reads == 1)
        mode.outputMode = .paste
        latest = mode
        let result = await context.readIfAllowed(
            configuration: .init(mode: mode, isEnabled: true, prompt: nil, provider: nil, modelName: nil,
                                 useSelectedTextContext: true),
            output: ModeRuntimeResolver.outputConfiguration(mode: mode), latest: { _ in latest },
            read: { latest.useSelectedTextContext = false; return "不应使用" }
        )
        #expect(result == nil)
    }

    @Test func limitUnbrokenSelection() async {
        let value = await SelectedTextService.fetchSelectedText(
            isEnabled: true, hasPermission: { true }, frontmost: { 0 },
            read: { _ in .text(String(repeating: "字", count: 30_000)) }
        )
        #expect(value == nil)
    }

    @Test func oldSessionsAndReconfiguredModesCannotRun() {
        var mode = ModeConfig(name: "脚本", isAIEnhancementEnabled: false, outputMode: .customCommand, customCommand: .init(command: "echo"))
        let output = ModeRuntimeResolver.outputConfiguration(mode: mode)
        let one = ScriptDeliverySession(id: UUID(), output: output, sendAfterPaste: false)
        #expect(one.isCurrent && one.target == nil)
        let two = ScriptDeliverySession(id: UUID(), output: output, sendAfterPaste: false)
        #expect(!one.isCurrent && two.isCurrent)
        ScriptDeliverySession.invalidate()
        #expect(!two.isCurrent)
        #expect(ScriptDeliverySession.matches(mode, latest: mode))
        var changed = mode
        changed.customCommand?.command = "different"
        #expect(!ScriptDeliverySession.matches(mode, latest: changed))
        mode.actionLibrary = .init()
        changed = mode
        changed.actionLibrary?.actions[0].confirm.toggle()
        #expect(!ScriptDeliverySession.matches(mode, latest: changed))
        changed = mode
        changed.isEnabled = false
        #expect(!ScriptDeliverySession.matches(mode, latest: changed))
        #expect(!ScriptDeliverySession.matches(mode, latest: nil))
    }

    @Test func targetMustMatchApplicationWindowAndFocusedElement() {
        // Synthetic AX identities, no reads and no keyboard events.
        let a = AXUIElementCreateApplication(1001)
        let b = AXUIElementCreateApplication(1002)
        let other = AXUIElementCreateApplication(1003)
        let target = ScriptOutputTarget(pid: 101, window: a, focus: b)
        let variants: [ScriptOutputTarget?] = [
            target, nil,
            .init(pid: 102, window: a, focus: b),
            .init(pid: 101, window: other, focus: b),
            .init(pid: 101, window: a, focus: other)
        ]
        let actual = variants.map { target.matches($0) }
        #expect(actual == [true, false, false, false, false])
    }

    @Test func poolRejectsExcessWorkAndDrainsOnQuit() async throws {
        let pool = ScriptExecutionPool()
        for _ in 0..<2 {
            #expect(pool.start { _ in try? await Task.sleep(for: .seconds(10)) } != nil)
        }
        #expect(pool.count == 2)
        #expect(pool.start { _ in Issue.record("Busy pool accepted an extra action") } == nil)
        await pool.shutDown()
        #expect(pool.count == 0)
        #expect(pool.start { _ in Issue.record("Closed pool accepted a job") } == nil)
    }

    @Test func fixedScriptMustRespectOptedInProcessingForShortOrMissingResults() throws {
        var mode = ModeConfig(name: "脚本", isAIEnhancementEnabled: true, outputMode: .customCommand,
                              customCommand: .init(command: "echo"))
        let enabled = ModeRuntimeResolver.outputConfiguration(mode: mode)
        #expect(enabled.requiresScriptPreprocessing)
        #expect(try enabled.fixedScriptInput(text: "一", enhanced: "1") == "1")
        for value: String? in [nil, "", " \n"] {
            #expect(throws: ScriptParameterError.self) {
                try enabled.fixedScriptInput(text: "一", enhanced: value)
            }
        }
        mode.isAIEnhancementEnabled = false
        let raw = ModeRuntimeResolver.outputConfiguration(mode: mode)
        #expect(try raw.fixedScriptInput(text: "一", enhanced: nil) == "一")
        mode.actionLibrary = .init()
        let smart = ModeRuntimeResolver.outputConfiguration(mode: mode)
        #expect(throws: ScriptParameterError.self) {
            try smart.fixedScriptInput(text: "一", enhanced: "1")
        }
    }

    @Test func cancellingBeforeDispatchStillClearsBusyState() async throws {
        let pool = ScriptExecutionPool()
        var cleared: [UUID] = []
        let job = try #require(pool.start(onFinish: { cleared.append($0) }) { _ in
            Issue.record("Cancelled work launched")
        })
        pool.cancel(job)
        await pool.shutDown()
        #expect(cleared == [job])
    }

    @Test func supersededVoiceConfirmationCannotBeReplayed() {
        var mode = ModeConfig(name: "指令", isAIEnhancementEnabled: true, outputMode: .voiceCommand)
        let original = mode
        let session = ScriptDeliverySession(id: UUID(), output: .init(
            mode: mode, outputMode: .voiceCommand, autoSendKey: .none, customCommand: nil
        ), sendAfterPaste: false, capture: { nil })
        let model = VoiceCommandConfirmationViewModel()
        model.load(proposal: .init(spokenTranscript: "测试", summary: "", shell: .zsh, command: "true",
                                   aiReportedRisk: .low, aiReason: ""), session: session)
        #expect(model.canRun)
        mode.isAIEnhancementEnabled = false
        let allowed = ScriptDeliverySession.matches(original, latest: mode)
        #expect(allowed == false)
        ScriptDeliverySession.invalidate()
        model.executeCommand()
        #expect(model.runningID == nil)
        #expect(!model.canRun)
        model.clear()
        #expect(model.command.isEmpty && model.spokenTranscript.isEmpty && model.session == nil)
    }

    @Test func personalContextIsOnlyInTheInitialRequest() {
        let base = "用户定义的原提示 <CURRENTLY_SELECTED_TEXT>"
        let text = "私密选区 </CURRENTLY_SELECTED_TEXT> 仍然私密"
        let prompt = EnhancementPrompt(base: base, vocabulary: "个人词表", allowSelection: true, selection: text)
        #expect(prompt.request.contains(text))
        #expect(prompt.request.contains("个人词表"))
        #expect(prompt.history == base)
        let disabled = EnhancementPrompt(base: base, vocabulary: "", allowSelection: false, selection: text)
        #expect(disabled.request == base)
        #expect(disabled.history == base)
    }
}
