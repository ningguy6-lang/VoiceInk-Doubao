import SwiftUI

struct AppSearchPanel: View {
    @EnvironmentObject private var navigation: MainWindowNavigation
    @EnvironmentObject private var models: TranscriptionModelManager
    @EnvironmentObject private var aiService: AIService
    @State private var library: [AppSearchResult] = []
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool
    let dismiss: () -> Void

    var body: some View {
        let matches = AppSearchIndex.results(for: query, library: library)
        ZStack(alignment: .top) {
            Color.black.opacity(0.20).ignoresSafeArea().onTapGesture { dismiss() }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索功能、模式和模型", text: $query)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .onSubmit {
                            if matches.indices.contains(selected) { open(matches[selected]) }
                        }
                        .onKeyPress(.downArrow) {
                            selected = min(selected + 1, max(0, matches.count - 1))
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            selected = max(selected - 1, 0)
                            return .handled
                        }
                    Button("Esc", action: dismiss)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .keyboardShortcut(.cancelAction)
                }
                .font(.title3)
                .padding(18)
                Divider()
                if matches.isEmpty {
                    ContentUnavailableView("没有匹配项", systemImage: "magnifyingglass",
                                           description: Text("可以尝试“豆包”“提示音”或“备份”"))
                        .frame(height: 210)
                } else {
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                                    Button { open(match) } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: match.page.icon)
                                                .frame(width: 20)
                                                .foregroundStyle(Color.accentColor)
                                            Text(match.title).lineLimit(1)
                                            Spacer()
                                            Text(match.page.title).font(.caption).foregroundStyle(.secondary)
                                            Image(systemName: "return")
                                                .font(.caption).opacity(index == selected ? 1 : 0)
                                        }
                                        .padding(.horizontal, 12)
                                        .frame(height: 39)
                                        .background(index == selected ? AppTheme.Accent.fill : .clear,
                                                    in: RoundedRectangle(cornerRadius: 9))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(index == selected ? .isSelected : [])
                                    .id(index)
                                }
                            }
                            .padding(8)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(height: CGFloat(min(matches.count, 9)) * 41 + 16)
                        .onChange(of: selected) { _, index in reader.scrollTo(index) }
                        .onChange(of: query) { _, _ in
                            reader.scrollTo(0, anchor: .top)
                        }
                    }
                }
                Divider()
                HStack {
                    Label("仅在本机搜索，不含历史正文和密钥", systemImage: "lock")
                    Spacer()
                    Text("↑ ↓ 选择    ↩ 打开")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18).padding(.vertical, 11)
            }
            .frame(width: 550)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(AppTheme.Border.card))
            .shadow(color: .black.opacity(0.2), radius: 28, y: 12)
            .padding(.top, 72)
        }
        .onChange(of: query) { _, _ in selected = 0 }
        .onAppear {
            library = ModeManager.shared.configurations.map { mode in
                let action = ShortcutAction.mode(mode.id)
                let key = ShortcutStore.shortcut(for: action)?.displayString
                let label = key.map { "\(mode.name) · \($0)" } ?? mode.name
                let gesture = ShortcutStore.gesture(for: action)?.mode?.gestureTitle ?? ""
                return .init(.modes, label, .mode(mode.id), "模式 专属键 录音键 快捷键 触发方式 \(gesture)")
            }
            for provider in ProviderDescriptor.catalog {
                let speech = provider.transcriptionModels.map(\.displayName)
                let enhancement = provider.aiProvider.map { aiService.availableModels(for: $0) } ?? []
                let names = (speech + enhancement).joined(separator: " ")
                library.append(.init(.models, provider.displayName, .provider(provider.id),
                                     provider.searchTerms + " " + names))
            }
            for model in models.allAvailableModels where model.provider.isLocalRecognition && models.isAvailableOnCurrentOS(model) {
                library.append(.init(.models, model.displayName, .localModel(model.displayName),
                                     "本地 离线 " + model.provider.rawValue))
            }
            focused = true
        }
        .onExitCommand(perform: dismiss)
    }

    private func open(_ match: AppSearchResult) {
        dismiss()
        navigation.openSearchResult(match)
    }
}
