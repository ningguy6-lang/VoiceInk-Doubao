// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Only built-in services with documented monetary endpoints are eligible.
/// Never derive a destination from the user's custom API base URL.
enum BillingProvider: String, Identifiable, CaseIterable, Sendable {
    case deepSeek = "DeepSeek"
    case doubao = "Doubao"
    case openRouter = "OpenRouter"
    case openAI = "OpenAI"
    case anthropic = "Anthropic"
    case mistral = "Mistral"
    case deepgram = "Deepgram"
    case soniox = "Soniox"
    case xAI = "xAI"

    var id: String { rawValue }
    var title: String { self == .doubao ? "豆包 · 火山引擎" : rawValue }

    var acceptsModelKey: Bool {
        self == .deepSeek || self == .openRouter || self == .deepgram
    }

    var supportsMonth: Bool {
        switch self {
        case .openAI, .anthropic, .doubao, .soniox, .xAI: true
        default: false
        }
    }

    var scope: String {
        switch self {
        case .deepSeek: "账户余额"
        case .doubao: "云账户余额与产品账单"
        case .openRouter: "密钥用量与账户余额"
        case .openAI, .anthropic: "组织费用"
        case .mistral: "组织本月限额用量"
        case .deepgram: "项目余额"
        case .soniox: "组织余额与月度费用"
        case .xAI: "团队预付余额与月度费用"
        }
    }

    var domain: String {
        switch self {
        case .deepSeek: "api.deepseek.com"
        case .doubao: "open.volcengineapi.com"
        case .openRouter: "openrouter.ai"
        case .openAI: "api.openai.com"
        case .anthropic: "api.anthropic.com"
        case .mistral: "api.mistral.ai"
        case .deepgram: "api.deepgram.com"
        case .soniox: "api.soniox.com"
        case .xAI: "management-api.x.ai"
        }
    }
}

enum BillingPeriod: String, CaseIterable, Sendable {
    case current = "本月"
    case previous = "上月"

    func window(now: Date, provider: BillingProvider) -> BillingWindow {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = provider == .doubao ? TimeZone(identifier: "Asia/Shanghai")! : .gmt
        let thisMonth = calendar.dateInterval(of: .month, for: now)!.start
        let start = self == .current ? thisMonth : calendar.date(byAdding: .month, value: -1, to: thisMonth)!
        let end = self == .current ? now : thisMonth
        let month = String(format: "%04d-%02d", calendar.component(.year, from: start), calendar.component(.month, from: start))
        return BillingWindow(start: start, end: end, month: month)
    }
}

struct BillingWindow: Sendable {
    let start: Date
    let end: Date
    let month: String
}

/// Transient input. Deliberately not Codable or part of provider settings.
struct BillingCredentials: Sendable {
    var key: String = ""
    var identifier: String = ""
    var sessionToken: String = ""

    func validated(for provider: BillingProvider) throws -> Self {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = sessionToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw BillingError.credential
        }
        if provider == .doubao || provider == .xAI || (provider == .deepgram && !id.isEmpty) {
            guard Self.isIdentifier(id) else { throw BillingError.identifier }
        }
        guard token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw BillingError.credential }
        return Self(key: key, identifier: id, sessionToken: token)
    }

    static func isIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 256 && value.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }
    }
}

enum BillingError: Error, LocalizedError, Equatable, Sendable {
    case credential, identifier, projectRequired, permission, invalidRequest, rateLimited
    case unavailable, offline, timeout, malformed, incomplete, redirect, noData, signature

    var errorDescription: String? {
        switch self {
        case .credential: "请检查密钥及其类型，确认密钥完整且未失效。"
        case .identifier: "请检查 ID，不能包含空格、网址或路径。"
        case .projectRequired: "无法唯一确定项目。请填写 Deepgram 项目 ID 再查。"
        case .permission: "此凭证没有相应的账单读取权限，请在服务商控制台检查授权。"
        case .invalidRequest: "服务商没有接受查询，请检查账户、查询时段及接口权限。"
        case .rateLimited: "查询过于频繁，请稍后重试。"
        case .unavailable: "官方服务暂时不可用，请稍后重试。"
        case .offline: "无法连接官方服务，请检查网络。"
        case .timeout: "查询超时，请稍后再试。"
        case .malformed: "返回的金额或账单格式无法确认，未显示不可靠的数值。"
        case .incomplete: "官方返回的数据不完整，未计算合计。"
        case .redirect: "已阻止网络重定向，凭证仅可发往官方接口。"
        case .noData: "官方未返回此范围内的金额记录。"
        case .signature: "签名校验失败，请检查火山引擎凭证、临时令牌和系统时间。"
        }
    }
}

struct BillingRow: Equatable, Sendable {
    let label: String
    let value: Decimal
    let currency: String?

    init(_ label: String, _ value: Decimal, _ currency: String? = "USD") {
        self.label = label
        self.value = value
        self.currency = currency
    }

    var formatted: String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 8
        let number = NSDecimalNumber(decimal: value)
        let amount = formatter.string(from: number) ?? number.stringValue
        let display = value != 0 && abs(value) < Decimal(sign: .plus, exponent: -8, significand: 1)
            ? number.stringValue : amount
        return "\(display) \(currency ?? "（账户币种）")"
    }
}

struct BillingSection: Equatable, Sendable {
    let title: String
    var rows: [BillingRow] = []
    var note: String? = nil
    var error: BillingError? = nil
}

/// Accept the two monetary formats in the APIs without passing through binary floats.
struct BillingAmount: Decodable, Sendable {
    let value: Decimal

    init(from decoder: Decoder) throws {
        let input = try decoder.singleValueContainer()
        if let number = try? input.decode(Decimal.self), !number.isNaN {
            value = number
            return
        }
        let raw = try input.decode(String.self)
        guard raw.utf8.count <= 48,
              raw.wholeMatch(of: #/-?[0-9]+(?:\.[0-9]+)?/#) != nil,
              let number = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")),
              !number.isNaN else { throw BillingError.malformed }
        value = number
    }
}

struct BillingTotals {
    private var amounts: [String: Decimal] = [:]

    mutating func add(_ value: Decimal, currency: String) throws {
        guard currency.wholeMatch(of: #/[A-Za-z]{3}/#) != nil else { throw BillingError.malformed }
        let key = currency.uppercased()
        let sum = amounts[key, default: 0] + value
        guard !sum.isNaN else { throw BillingError.malformed }
        amounts[key] = sum
    }

    func rows(_ label: String) throws -> [BillingRow] {
        guard !amounts.isEmpty else { throw BillingError.noData }
        return amounts.keys.sorted().map { BillingRow(label, amounts[$0]!, $0) }
    }
}
