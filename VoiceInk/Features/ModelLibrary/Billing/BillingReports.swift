// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension BillingClient {
    func deepSeek(_ auth: BillingCredentials) async throws -> BillingSection {
        struct Response: Decodable {
            struct Wallet: Decodable {
                let currency: String
                let total_balance, topped_up_balance, granted_balance: BillingAmount
            }
            let is_available: Bool
            let balance_infos: [Wallet]
        }
        let result: Response = try await fetch(Self.request(.deepSeek, path: "/user/balance", auth: auth))
        guard !result.balance_infos.isEmpty else { throw BillingError.noData }
        var rows = [BillingRow]()
        for wallet in result.balance_infos {
            let currency = wallet.currency.uppercased()
            guard ["CNY", "USD"].contains(currency) else { throw BillingError.malformed }
            rows += [
                BillingRow("可用余额", wallet.total_balance.value, currency),
                BillingRow("充值余额", wallet.topped_up_balance.value, currency),
                BillingRow("赠金余额", wallet.granted_balance.value, currency),
            ]
        }
        return BillingSection(title: "DeepSeek 账户", rows: rows,
                              note: result.is_available ? "当前余额可供 API 调用。" : "官方提示余额不足，当前无法调用 API。")
    }

    func openRouter(_ auth: BillingCredentials, account: Bool) async throws -> BillingSection {
        if account {
            struct Response: Decodable {
                struct Credits: Decodable { let total_credits, total_usage: BillingAmount }
                let data: Credits
            }
            let result: Response = try await fetch(Self.request(.openRouter, path: "/api/v1/credits", auth: auth))
            let purchased = result.data.total_credits.value
            let used = result.data.total_usage.value
            return BillingSection(title: "OpenRouter 账户", rows: [
                BillingRow("剩余额度", purchased - used), BillingRow("累计使用", used), BillingRow("累计购买", purchased),
            ], note: "剩余额度由官方累计购买额减去累计使用额得出。")
        }
        struct Response: Decodable {
            struct Usage: Decodable {
                let usage: BillingAmount
                let limit_remaining, usage_monthly, usage_daily: BillingAmount?
            }
            let data: Usage
        }
        let result: Response = try await fetch(Self.request(.openRouter, path: "/api/v1/key", auth: auth))
        let key = result.data
        var rows: [BillingRow] = []
        if let month = key.usage_monthly { rows.append(BillingRow("本月使用", month.value)) }
        if let today = key.usage_daily { rows.append(BillingRow("今日使用", today.value)) }
        rows.append(BillingRow("累计使用", key.usage.value))
        if let remaining = key.limit_remaining { rows.append(BillingRow("密钥剩余额度", remaining.value)) }
        return BillingSection(title: "当前密钥 · UTC", rows: rows,
                              note: "仅统计这把密钥的 OpenRouter 额度。账户余额需使用管理密钥查询。")
    }

    func deepgram(_ auth: BillingCredentials) async throws -> BillingSection {
        struct Projects: Decodable {
            struct Project: Decodable { let project_id: String }
            let projects: [Project]
        }
        struct Balances: Decodable {
            struct Balance: Decodable { let amount: BillingAmount; let units: String }
            let balances: [Balance]
        }
        var projectID = auth.identifier
        if projectID.isEmpty {
            let result: Projects = try await fetch(Self.request(.deepgram, path: "/v1/projects", auth: auth))
            guard result.projects.count == 1, let only = result.projects.first,
                  BillingCredentials.isIdentifier(only.project_id) else { throw BillingError.projectRequired }
            projectID = only.project_id
        }
        let result: Balances = try await fetch(Self.request(
            .deepgram, path: "/v1/projects/\(projectID)/balances", auth: auth
        ))
        var totals = BillingTotals()
        for item in result.balances {
            try totals.add(item.amount.value, currency: item.units)
        }
        return BillingSection(title: "Deepgram 项目", rows: try totals.rows("项目余额"),
                              note: "按币种分别合计此项目的余额。")
    }

    func mistral(_ auth: BillingCredentials) async throws -> BillingSection {
        struct Response: Decodable {
            struct Limits: Decodable {
                struct Usage: Decodable {
                    let total_usage, usage, usage_limit: BillingAmount?
                    let no_monthly_limit: Bool?
                }
                let currency: String
                let completion: Usage
            }
            let limits: Limits
        }
        let response: Response = try await fetch(Self.request(.mistral, path: "/v1/admin/spend-limit", auth: auth))
        let usage = response.limits.completion
        guard let used = usage.total_usage ?? usage.usage else { throw BillingError.noData }
        let currency = response.limits.currency.uppercased()
        guard currency.wholeMatch(of: #/[A-Z]{3}/#) != nil else { throw BillingError.malformed }
        var rows = [BillingRow(usage.total_usage == nil ? "本月 API 已用" : "本月已用合计", used.value, currency)]
        if usage.no_monthly_limit != true, let limit = usage.usage_limit {
            rows.append(BillingRow("本月支出限额", limit.value, currency))
        }
        return BillingSection(title: "Mistral 组织", rows: rows, note: "仅显示计入本月支出限额的金额，可能包含 Vibe 用量。")
    }

    func sonioxBalance(_ auth: BillingCredentials) async throws -> BillingSection {
        struct Response: Decodable {
            let available_balance_usd, free_balance_usd, used_balance_usd: BillingAmount
            let invoice_billing_enabled: Bool
        }
        let result: Response = try await fetch(Self.request(.soniox, path: "/v1/organization/balance", auth: auth))
        return BillingSection(title: "组织预付余额", rows: [
            BillingRow("可用预付余额", result.available_balance_usd.value),
            BillingRow("其中赠金", result.free_balance_usd.value),
            BillingRow("累计已用预付款", result.used_balance_usd.value),
        ], note: result.invoice_billing_enabled ? "此组织已开通账单结算，费用可能通过发票收取。" : nil)
    }

    func sonioxCost(_ auth: BillingCredentials, window: BillingWindow) async throws -> BillingSection {
        struct Response: Decodable {
            let month: String
            let usage_usd: BillingAmount
            let api_usage_usd, free_usage_usd, invoiced_usage_usd: BillingAmount?
        }
        let result: Response = try await fetch(Self.request(
            .soniox, path: "/v1/organization/usage/monthly", query: ["month": window.month], auth: auth
        ))
        guard result.month == window.month else { throw BillingError.incomplete }
        var rows = [BillingRow("月度总费用", result.usage_usd.value)]
        if let api = result.api_usage_usd { rows.append(BillingRow("其中 API 用量", api.value)) }
        if let free = result.free_usage_usd { rows.append(BillingRow("赠金抵扣", free.value)) }
        if let invoice = result.invoiced_usage_usd { rows.append(BillingRow("发票结算", invoice.value)) }
        return BillingSection(title: "组织费用 · \(window.month) UTC", rows: rows,
                              note: "总费用包含所有项目和控制台用量。API 用量与结算明细可能重叠。")
    }

    func xAIBalance(_ auth: BillingCredentials) async throws -> BillingSection {
        struct Response: Decodable {
            struct Cents: Decodable { let val: BillingAmount }
            let total: Cents
        }
        let result: Response = try await fetch(Self.request(
            .xAI, path: "/v1/billing/teams/\(auth.identifier)/prepaid/balance", auth: auth
        ))
        return BillingSection(title: "团队预付余额", rows: [BillingRow("预付账面值", result.total.val.value / 100)],
                              note: "按官方账本保留金额的正负号，已将美分换算为美元。")
    }

    func xAICost(_ auth: BillingCredentials, window: BillingWindow) async throws -> BillingSection {
        struct Response: Decodable {
            struct Series: Decodable {
                struct Point: Decodable { let values: [BillingAmount] }
                let dataPoints: [Point]
            }
            let timeSeries: [Series]
            let limitReached: Bool?
        }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .gmt
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let body = try JSONSerialization.data(withJSONObject: ["analyticsRequest": [
            "timeRange": ["startTime": format.string(from: window.start), "endTime": format.string(from: window.end),
                          "timezone": "Etc/GMT"],
            "timeUnit": "TIME_UNIT_DAY",
            "values": [["name": "usd", "aggregation": "AGGREGATION_SUM"]],
            "groupBy": [], "filters": [],
        ] as [String: Any]])
        let result: Response = try await fetch(Self.request(
            .xAI, path: "/v1/billing/teams/\(auth.identifier)/usage", auth: auth, body: body
        ))
        guard result.limitReached != true else { throw BillingError.incomplete }
        var totals = BillingTotals()
        for series in result.timeSeries {
            for point in series.dataPoints {
                guard point.values.count == 1 else { throw BillingError.malformed }
                try totals.add(point.values[0].value, currency: "USD")
            }
        }
        return BillingSection(title: "团队费用 · \(window.month) UTC", rows: try totals.rows("月度费用"))
    }
}
