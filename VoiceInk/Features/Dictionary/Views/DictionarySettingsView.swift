import SwiftUI

struct DictionarySettingsView: View {
    @EnvironmentObject private var navigation: MainWindowNavigation
    @State private var selectedSection: DictionarySection = .replacements
    @State private var isSettingsPresented = false
    @AppStorage(AutoLearnSettings.hasFailureKey) private var hasAutoLearnFailure = false
    private let dictionaryInfoMessage: LocalizedStringKey =
        "「自动替换词」会在识别后自动纠正固定错词或缩写；「专业词库」帮助语音识别和 AI 后处理准确保留人名、项目名与专业术语。"

    enum DictionarySection: String, CaseIterable, Hashable {
        case replacements = "自动替换词"
        case spellings = "专业词库"

        var description: String {
            switch self {
            case .spellings:
                return "帮助语音识别与 AI 后处理准确识别人名、技术术语与专有拼写。"
            case .replacements:
                return "转写结束后自动把常识别错的词语、缩写或口头禅替换为目标文本。"
            }
        }

        var systemImage: String {
            switch self {
            case .spellings:
                return "character.book.closed"
            case .replacements:
                return "arrow.left.arrow.right"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    sectionSelector
                    selectedSectionForm
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 600, minHeight: 500)
        .sidePanel(isPresented: $isSettingsPresented) {
            DictionarySettingsPanel {
                isSettingsPresented = false
            }
        }
        .onChange(of: navigation.dictionarySettingsRequested, initial: true) { _, requested in
            if requested {
                isSettingsPresented = true
                navigation.dictionarySettingsRequested = false
            }
        }
    }

    private var headerSection: some View {
        AppScreenHeader(
            title: "词典与替换",
            infoMessage: dictionaryInfoMessage,
            infoURL: "https://tryvoiceink.com/docs/auto-learn-dictionary"
        ) {
            HStack(spacing: 8) {
                if hasAutoLearnFailure {
                    AppIconButton(
                        systemName: "exclamationmark.triangle.fill",
                        help: "自动学习词典出现异常"
                    ) {
                        isSettingsPresented = true
                    }
                }
                settingsButton
            }
        }
    }

    private var settingsButton: some View {
        AppIconButton(
            systemName: "gearshape.fill",
            help: "词典与自动学习设置"
        ) {
            isSettingsPresented.toggle()
        }
    }

    private var sectionSelector: some View {
        DictionarySectionSwitcher(selection: $selectedSection)
    }

    private var selectedSectionForm: some View {
        DictionaryGroupedSection {
            selectedSectionContent
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var selectedSectionContent: some View {
        switch selectedSection {
        case .spellings:
            VocabularyView()
        case .replacements:
            WordReplacementView()
        }
    }
}

private struct DictionaryGroupedSection<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(sectionBackground)
        .overlay(sectionBorder)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sectionBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(AppTheme.Surface.card)
    }

    private var sectionBorder: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(AppTheme.Border.control.opacity(0.16), lineWidth: 1)
    }
}

private struct DictionarySectionSwitcher: View {
    @Binding var selection: DictionarySettingsView.DictionarySection

    var body: some View {
        HStack(spacing: 10) {
            ForEach(DictionarySettingsView.DictionarySection.allCases, id: \.self) { section in
                DictionarySectionButton(
                    section: section,
                    isSelected: selection == section
                ) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        selection = section
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct DictionarySectionButton: View {
    let section: DictionarySettingsView.DictionarySection
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            DictionarySectionButtonLabel(
                title: LocalizedStringKey(section.rawValue),
                icon: section.systemImage,
                isSelected: isSelected
            )
        }
        .buttonStyle(.plain)
        .help(section.description)
    }
}

private struct DictionarySectionButtonLabel: View {
    let title: LocalizedStringKey
    let icon: String
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .symbolRenderingMode(.hierarchical)

            Text(title)
                .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
        }
        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            AppCardBackground(isSelected: isSelected, cornerRadius: 22)
        )
        .contentShape(Rectangle())
    }
}
