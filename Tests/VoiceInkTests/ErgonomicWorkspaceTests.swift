// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-12-04.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import Foundation
import Testing
@testable import VoiceInk

struct ErgonomicWorkspaceTests {
    @Test func navigationResolvesLegacyDashboardToModesAndSupportsShortcuts() {
        #expect(ViewType.resolve(destination: "Dashboard") == .modes)
        #expect(ViewType.resolve(destination: "Modes") == .modes)
        #expect(ViewType.resolve(destination: "Shortcuts") == .shortcuts)
        #expect(ViewType.resolve(destination: "History") == .history)
        #expect(ViewType.resolve(destination: "AI Models") == .models)
        #expect(ViewType.resolve(destination: "Settings") == .settings)
        #expect(ViewType.resolve(destination: "Unknown") == nil)
    }

    @Test func resizableWindowLayoutBoundsAreErgonomic() {
        #expect(AppWindowLayout.minimumWidth >= 960)
        #expect(AppWindowLayout.defaultWidth >= AppWindowLayout.minimumWidth)
        #expect(AppWindowLayout.defaultHeight >= AppWindowLayout.minimumHeight)
    }

    @Test func modeConfigDraftEqualityDetectsPipelineEdits() {
        let baseConfig = ModeConfig(
            name: "测试模式",
            isAIEnhancementEnabled: false,
            outputMode: .customCommand,
            customCommand: ModeCustomCommand(
                sourceKind: .appleShortcut,
                appleShortcutName: "早间简报",
                appleShortcutOutputHandling: .ignore
            )
        )

        let draftA = ModeConfigDraft(mode: .edit(baseConfig), modeManager: ModeManager.shared)
        var draftB = draftA
        #expect(draftA == draftB)

        draftB.appleShortcutName = "创建备忘录"
        #expect(draftA != draftB)

        draftB = draftA
        draftB.appleShortcutOutputHandling = .pasteOutput
        #expect(draftA != draftB)

        draftB = draftA
        draftB.outputMode = .paste
        draftB.isAIEnhancementEnabled = true
        draftB.targetTranslationLanguage = TranslationTargetLanguage.english.rawValue
        #expect(draftA != draftB)
    }
}
