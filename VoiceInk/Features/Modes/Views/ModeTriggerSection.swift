import SwiftUI

struct ModeTriggerSection: View {
    @Binding var appConfigs: [AppConfig]
    @Binding var websiteConfigs: [URLConfig]
    @Binding var triggerGroups: [ModeTriggerGroup]
    @Binding var triggerWords: [String]
    @Binding var isDefault: Bool
    let allowsDefaultMode: Bool
    let modeId: UUID
    let cleanURL: (String) -> String

    @EnvironmentObject private var modeWarmupStore: ModeFormWarmupStore

    @State private var isShowingTriggerPicker = false
    @State private var triggerSearchText = ""

    private var hasSelectedTriggers: Bool {
        !triggerGroups.isEmpty || !appConfigs.isEmpty || !websiteConfigs.isEmpty || !triggerWords.isEmpty
    }

    var body: some View {
        Section("触发与快捷键") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("专属快捷键")
                    InfoTip("为本模式绑定独立全局快捷键。按下后直接启动录音并执行本模式的后处理，与其他模式互不干扰。")

                    Spacer()

                    ShortcutRecorder(
                        action: .mode(modeId),
                        emptyTitle: "点击绑定",
                        showsClearButton: true
                    )
                    .frame(minHeight: 28)
                }

                Text("不同模式可绑定不同快捷键，按下即直接录音并走对应后处理。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if allowsDefaultMode {
                Toggle(isOn: $isDefault) {
                    HStack(spacing: 6) {
                        Text("设为默认模式")
                        InfoTip("按下主快捷键且未命中特定应用或网站时，默认使用此模式。")
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("自动匹配")
                    InfoTip("可选：按当前前台应用、浏览器网站或语音触发词自动切换到此模式。")

                    Spacer()

                    if !hasSelectedTriggers {
                        Text("未设置")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }

                    AddIconButton(helpText: "添加应用、网站或语音触发词") {
                        triggerSearchText = ""
                        isShowingTriggerPicker = true
                        modeWarmupStore.refreshInstalledApps()
                    }
                    .popover(isPresented: $isShowingTriggerPicker, arrowEdge: .bottom) {
                        TriggerPickerPopover(
                            installedApps: modeWarmupStore.installedApps,
                            isLoadingApps: modeWarmupStore.isLoadingInstalledApps,
                            currentModeId: modeId,
                            appConfigs: $appConfigs,
                            websiteConfigs: $websiteConfigs,
                            triggerGroups: $triggerGroups,
                            triggerWords: $triggerWords,
                            searchText: $triggerSearchText,
                            cleanURL: cleanURL
                        )
                    }
                }

                if hasSelectedTriggers {
                    ModeTriggerSelectionView(
                        appConfigs: $appConfigs,
                        websiteConfigs: $websiteConfigs,
                        triggerGroups: $triggerGroups,
                        triggerWords: $triggerWords,
                        installedApps: modeWarmupStore.installedApps,
                        cleanURL: cleanURL,
                        loadInstalledAppsIfNeeded: modeWarmupStore.refreshInstalledApps
                    )
                }
            }
        }
    }
}
