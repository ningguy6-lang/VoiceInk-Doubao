// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct BillingButton: View {
    var provider: BillingProvider? = nil
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            Label("余额与费用", systemImage: "wallet.pass")
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .sheet(isPresented: $presented) { BillingSheet(initial: provider) }
    }
}

struct BillingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection: BillingProvider
    private let providers = ProviderDescriptor.catalog

    init(initial: BillingProvider? = nil) {
        _selection = State(initialValue: initial ?? BillingProvider.allCases.first {
            $0.acceptsModelKey && APIKeyManager.shared.hasAPIKey(forProvider: $0.rawValue)
        } ?? .deepSeek)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "wallet.pass.fill").foregroundStyle(WorkspaceSurface.iris)
                Text("余额与费用").font(.title3.bold())
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .font(.title3)
            .padding(.horizontal, 22)
            .frame(height: 58)
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(BillingProvider.allCases) { provider in
                            providerRow(provider)
                        }
                    }
                    .padding(10)
                }
                .frame(width: 218)
                Divider()
                BillingPane(provider: selection)
                    .id(selection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
            Divider()
            HStack(spacing: 7) {
                Image(systemName: "lock.shield")
                Text("仅手动查账，不发送录音或转写。临时凭证和查询结果不写入配置或备份。")
                Spacer()
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 22)
            .frame(height: 40)
        }
        .frame(width: 796, height: 570)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func providerRow(_ item: BillingProvider) -> some View {
        let selected = selection == item
        return Button { selection = item } label: {
            HStack(spacing: 10) {
                if let descriptor = providers.first(where: { $0.providerKey == item.rawValue }) {
                    ProviderBrandIcon(descriptor: descriptor, fallbackSystemImage: "cloud", isSelected: selected,
                                      size: 30, iconSize: 14)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.body.weight(.semibold))
                    Text(item.scope).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(WorkspaceSurface.iris)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 48)
            .background(WorkspaceSurface.iris.opacity(selected ? 0.13 : 0),
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct BillingPane: View {
    let provider: BillingProvider
    @State private var routerAccount = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(provider.title).font(.system(size: 22, weight: .bold))
                    Label(provider.domain, systemImage: "lock.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if provider == .openRouter {
                    Picker("查询范围", selection: $routerAccount) {
                        Text("当前密钥").tag(false)
                        Text("账户总额").tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
            }
            BillingQueryView(provider: provider, routerAccount: routerAccount)
                .id(routerAccount)
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
    }
}

private struct BillingQueryView: View {
    let provider: BillingProvider
    let routerAccount: Bool
    @State private var period = BillingPeriod.current
    @State private var input = BillingCredentials()
    @State private var temporaryKey = false
    @State private var results: [BillingSection] = []
    @State private var checkedAt: Date?
    @State private var failure: BillingError?
    @State private var task: Task<Void, Never>?

    private var hasModelKey: Bool {
        provider.acceptsModelKey && !routerAccount && APIKeyManager.shared.hasAPIKey(forProvider: provider.rawValue)
    }
    private var useSaved: Bool { hasModelKey && !temporaryKey }
    private var canQuery: Bool {
        (useSaved || !input.key.isEmpty) &&
        (!([.xAI, .doubao].contains(provider)) || !input.identifier.isEmpty)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let checkedAt {
                    HStack {
                        Text("查询于 \(checkedAt.formatted(date: .abbreviated, time: .standard))")
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("返回查询") { clear() }
                        if useSaved && provider != .deepgram {
                            Button("刷新") { submit() }
                        }
                    }
                    ForEach(results.indices, id: \.self) { index in
                        BillingResultCard(section: results[index])
                    }
                    Text("金额可能包含其他应用的用量。账单可能延迟，最终金额以服务商结算为准。")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    queryForm
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 3)
            .padding(.vertical, 6)
            .padding(.bottom, 16)
        }
        .privacySensitive()
        .onReceive(NotificationCenter.default.publisher(for: .aiProviderKeyChanged)) { _ in clear() }
        .onDisappear { clear() }
    }

    private var queryForm: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    WorkspaceSectionTitle(title: provider.scope, symbol: "creditcard")
                    Spacer(minLength: 4)
                    if provider.supportsMonth {
                        Picker("账单月份", selection: $period) {
                            ForEach(BillingPeriod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                        .onChange(of: period) { failure = nil }
                    }
                }
                Text(instructions)
                    .font(.body).foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                if hasModelKey {
                    Toggle("使用已配置的 API Key", isOn: Binding(
                        get: { !temporaryKey }, set: { temporaryKey = !$0; clear() }
                    ))
                }
                if provider == .deepgram {
                    TextField("项目 ID（仅有一个项目时可留空）", text: $input.identifier)
                }
                if provider == .xAI {
                    TextField("团队 ID", text: $input.identifier)
                }
                if provider == .doubao {
                    Grid(alignment: .leading, verticalSpacing: 9) {
                        GridRow {
                            Text("AK")
                            SecureField("Access Key ID", text: $input.identifier)
                        }
                        GridRow {
                            Text("SK")
                            SecureField("Secret Access Key", text: $input.key)
                        }
                        GridRow {
                            Text("令牌")
                            SecureField("Security Token（仅临时凭证需要）", text: $input.sessionToken)
                        }
                    }
                } else if !useSaved {
                    SecureField(keyPrompt, text: $input.key)
                }
            }
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)
            .padding(18)
            .background(WorkspaceSurface(radius: 15))
            .disabled(task != nil)
            if let failure {
                Label(failure.localizedDescription, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if task != nil {
                    ProgressView().controlSize(.small)
                    Text("正在查询官方接口…").foregroundStyle(.secondary)
                    Spacer()
                    Button("取消") { clear() }
                } else {
                    Text("金额可能包含其他应用的用量。").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button { submit() } label: {
                        Label(failure == nil ? "查询" : "重试", systemImage: "arrow.clockwise")
                            .frame(minWidth: 66)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!canQuery)
                }
            }
        }
    }

    private var keyPrompt: String {
        switch provider {
        case .openAI, .anthropic, .mistral: "Admin API Key"
        case .xAI: "Management API Key"
        case .openRouter where routerAccount: "Management API Key"
        case .soniox: "Organization API Key（snx_org_…）"
        default: "本次查询使用的 API Key"
        }
    }

    private var instructions: String {
        switch provider {
        case .deepSeek: "可查看可用余额、充值余额和赠金。官方余额接口未提供累计消费。"
        case .openRouter where routerAccount: "使用管理密钥查询账户累计购买、使用和剩余额度。"
        case .openRouter: "查询此密钥今日、本月和累计用量。密钥限额与账户余额分开显示。"
        case .doubao: "请用火山引擎只读凭证，语音密钥无法查账。余额需要 QueryBalanceAcct 权限，月账单需要 ListBillOverviewByProd 权限。余额为当前值，账单按北京时间汇总所有产品。"
        case .openAI, .anthropic: "需要可读取组织费用的管理密钥。按 UTC 自然月汇总可见项目的 API 费用。"
        case .mistral: "使用管理密钥查看组织本月计入支出限额的金额。"
        case .deepgram: "需要具备读取项目余额权限的密钥。有多个项目时，请指定要查询的项目。"
        case .soniox: "需要组织级密钥。余额为当前预付金额，费用按 UTC 自然月汇总。"
        case .xAI: "使用具备账单读取权限的团队管理密钥。预付余额为当前值，费用按 UTC 自然月汇总。"
        }
    }

    private func clear() {
        task?.cancel()
        task = nil
        input = BillingCredentials()
        results = []
        checkedAt = nil
        failure = nil
    }

    private func submit() {
        guard task == nil else { return }
        var credentials = input
        if useSaved {
            credentials.key = APIKeyManager.shared.getAPIKey(forProvider: provider.rawValue) ?? ""
        }
        clear()
        task = Task { @MainActor [credentials] in
            defer { if !Task.isCancelled { task = nil } }
            do {
                let data = try await BillingClient().query(provider, credentials: credentials,
                                                           period: period, routerAccount: routerAccount)
                try Task.checkCancellation()
                results = data
                checkedAt = Date()
            } catch {
                guard !Task.isCancelled else { return }
                failure = error as? BillingError ?? .unavailable
            }
        }
    }
}

private struct BillingResultCard: View {
    let section: BillingSection

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            WorkspaceSectionTitle(title: section.title, symbol: "creditcard")
            if let error = section.error {
                Label(error.localizedDescription, systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
            ForEach(section.rows.indices, id: \.self) { index in
                let row = section.rows[index]
                if index == 1 { Divider() }
                HStack(alignment: .firstTextBaseline) {
                    Text(row.label).foregroundStyle(.secondary)
                    Spacer()
                    Text(row.formatted)
                        .font(.system(size: index == 0 ? 22 : 14, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(index == 0 ? WorkspaceSurface.iris : Color.primary)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                .accessibilityElement(children: .combine)
            }
            if let note = section.note {
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(WorkspaceSurface(tint: section.error == nil ? WorkspaceSurface.iris : .orange, radius: 15))
    }
}
