import SwiftUI

enum HistoryDetailPresentation {
    case mainWindow
    case quickPanel
}

struct TranscriptionDetailView: View {
    let transcription: Transcription
    @Binding var isInfoPresented: Bool
    let onBack: () -> Void
    let onTranscriptionUpdated: (Transcription) -> Void
    var presentation: HistoryDetailPresentation = .mainWindow
    var onPaste: (() -> Void)? = nil

    private var audioURL: URL? { transcription.availableHistoryAudioURL }
    private var playbackURL: URL? { presentation == .mainWindow ? audioURL : nil }
    private var rendersMarkdown: Bool { presentation == .mainWindow }

    private var footerHeight: CGFloat {
        QuickPanelMetrics.footerHeight
            + (playbackURL == nil ? 0 : HistoryLayout.playerHeight + HistoryLayout.playerSpacing)
    }

    var body: some View {
        QuickPanelScaffold(footerHeight: footerHeight) {
            ScrollView {
                transcriptionContent
                    .padding(.horizontal, HistoryLayout.detailInset)
                    .padding(.top, HistoryLayout.detailTopInset)
                    .padding(.bottom, footerHeight + HistoryLayout.detailBottomSpacing)
            }
            .scrollIndicators(.never)
        } header: {
            header
        } footer: {
            footer
        }
        .id(transcription.id)
        .sidePanel(isPresented: $isInfoPresented, dismissOnExitCommand: false) {
            TranscriptionInfoSidePanel(transcription: transcription) {
                isInfoPresented = false
            }
            .id(transcription.id)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
            }
            .buttonStyle(.plain)
            .keyboardShortcut("[", modifiers: .command)
            .help("Back to history")
            .accessibilityLabel("Back to history")

            Text("Transcription Details")
                .font(.system(size: 14, weight: .semibold))

            Spacer()

            if presentation == .quickPanel {
                HistoryWindowDragArea()
                    .frame(width: 120)
                    .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, HistoryLayout.headerInset)
        .frame(height: 52)
    }

    private var transcriptionContent: some View {
        let enhancementText = transcription.historyEnhancementDetailText

        return VStack(alignment: .leading, spacing: 12) {
            if presentation == .mainWindow {
                HistoryChangesPanel(transcription: transcription)
            }
            if let enhancementText {
                HistoryTranscriptionTextCard(
                    text: enhancementText,
                    title: "Enhanced",
                    surface: AppTheme.Surface.control,
                    rendersMarkdown: rendersMarkdown
                )
            }

            HistoryTranscriptionTextCard(
                text: transcription.text,
                title: transcription.rawText != nil ? "文本处理后" : (enhancementText == nil ? nil : "Original"),
                rendersMarkdown: rendersMarkdown
            )
            if presentation == .mainWindow, let raw = transcription.rawText {
                HistoryTranscriptionTextCard(text: raw, title: "识别原文", rendersMarkdown: false)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: HistoryLayout.playerSpacing) {
            if let playbackURL {
                HistoryAudioPlayer(url: playbackURL)
                    .padding(.horizontal, HistoryLayout.detailInset)
            }

            HistoryDetailActionBar(
                transcription: transcription,
                audioURL: audioURL,
                isInfoPresented: isInfoPresented,
                onToggleInfo: { isInfoPresented.toggle() },
                onTranscriptionUpdated: onTranscriptionUpdated,
                onPaste: onPaste
            )
        }
        .frame(height: footerHeight)
    }
}

private struct HistoryTranscriptionTextCard: View {
    let text: String
    var title: LocalizedStringKey? = nil
    var surface = AppTheme.Surface.window
    var rendersMarkdown = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(spacing: 12) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppTheme.Text.secondary)

                    Spacer()
                    copyButton
                }
            }

            HStack(alignment: .top, spacing: 12) {
                textContent
                    .frame(maxWidth: .infinity, alignment: .leading)

                if title == nil {
                    copyButton
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(HistoryCardBackground(surface: surface))
    }

    private var copyButton: some View {
        CopyIconButton(textToCopy: text, accessibilityLabel: "Copy text")
    }

    private var textContent: some View {
        Group {
            if rendersMarkdown {
                MarkdownContentView(text, fontSize: 14, foregroundColor: AppTheme.Text.primary)
            } else {
                Text(text)
                    .font(.system(size: 14))
                    .foregroundStyle(AppTheme.Text.primary)
                    .textSelection(.enabled)
            }
        }
        .lineSpacing(3)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct HistoryChangesPanel: View {
    let transcription: Transcription
    @State private var expanded = false
    @State private var selection = 0
    @State private var lines: [HistoryDiffLine]?

    private struct Comparison: Equatable {
        let name: String
        let source: String
        let result: String
    }

    private var comparisons: [Comparison] {
        let processed = transcription.text
        let final = transcription.preferredHistoryText
        var steps: [Comparison] = []
        if let raw = transcription.rawText, raw != processed {
            if final != processed && final != raw {
                steps.append(.init(name: "全部改动", source: raw, result: final))
            }
            steps.append(.init(name: "文本处理", source: raw, result: processed))
        }
        if final != processed {
            steps.append(.init(name: "AI 后处理", source: processed, result: final))
        }
        return steps
    }

    var body: some View {
        let steps = comparisons
        if let step = steps.indices.contains(selection) ? steps[selection] : steps.first {
            DisclosureGroup(isExpanded: $expanded) {
                if expanded {
                    VStack(alignment: .leading, spacing: 12) {
                        if steps.count > 1 {
                            Picker("比较步骤", selection: $selection) {
                                ForEach(steps.indices, id: \.self) { i in Text(steps[i].name).tag(i) }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        }
                        if let lines {
                            TranscriptChangesView(changes: lines)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .padding(.top, 12)
                    .task(id: step) {
                        lines = nil
                        let work = Task.detached(priority: .userInitiated) {
                            HistoryTextDiff.lines(from: step.source, to: step.result)
                        }
                        let result = await work.value
                        guard !Task.isCancelled else { return }
                        lines = result
                    }
                }
            } label: {
                Label("对比改动", systemImage: "text.badge.checkmark")
                    .font(.headline)
            }
            .padding(16)
            .background(HistoryCardBackground(surface: AppTheme.Surface.control))
        }
    }
}
