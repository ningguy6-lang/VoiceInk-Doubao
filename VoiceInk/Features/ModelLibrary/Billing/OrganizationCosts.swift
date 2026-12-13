// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

private struct CostPage<Item: Decodable>: Decodable {
    let data: [Item]
    let has_more: Bool
    let next_page: String?
}

extension BillingClient {
    func organizationCost(_ provider: BillingProvider, auth: BillingCredentials,
                          window: BillingWindow) async throws -> BillingSection {
        struct OpenAIDay: Decodable {
            struct Result: Decodable {
                struct Amount: Decodable { let value: BillingAmount; let currency: String }
                let amount: Amount
            }
            let results: [Result]
        }
        struct ClaudeRow: Decodable {
            struct Cost: Decodable { let amount: BillingAmount; let currency: String }
            let cost: Cost
        }
        let path: String
        var params: [String: String]
        switch provider {
        case .openAI:
            path = "/v1/organization/costs"
            params = ["start_time": String(Int(window.start.timeIntervalSince1970)),
                      "end_time": String(Int(window.end.timeIntervalSince1970)), "limit": "31"]
        case .anthropic:
            path = "/v1/organizations/analytics/cost"
            let iso = ISO8601DateFormatter()
            params = ["starting_at": iso.string(from: window.start), "ending_at": iso.string(from: window.end)]
        default: throw BillingError.invalidRequest
        }

        var cursors: Set<String> = []
        var totals = BillingTotals()
        while true {
            let request = try Self.request(provider, path: path, query: params, auth: auth)
            let more: Bool
            let cursor: String?
            if provider == .openAI {
                let page: CostPage<OpenAIDay> = try await fetch(request)
                for day in page.data {
                    for row in day.results {
                        try totals.add(row.amount.value.value, currency: row.amount.currency)
                    }
                }
                (more, cursor) = (page.has_more, page.next_page)
            } else {
                let page: CostPage<ClaudeRow> = try await fetch(request)
                for row in page.data {
                    guard row.cost.currency.uppercased() == "USD" else { throw BillingError.malformed }
                    // Claude reports fractional cents, unlike OpenAI's currency major units.
                    try totals.add(row.cost.amount.value / 100, currency: "USD")
                }
                (more, cursor) = (page.has_more, page.next_page)
            }
            guard more else { break }
            guard let cursor, !cursor.isEmpty, cursor.utf8.count <= 4096,
                  cursors.count < 19, cursors.insert(cursor).inserted else { throw BillingError.incomplete }
            params["page"] = cursor
        }
        return BillingSection(title: "组织费用 · \(window.month) UTC", rows: try totals.rows("月度费用"),
                              note: provider == .anthropic ? "已计入折扣，尚未抵扣赠金。此接口处于 Beta 阶段。" : nil)
    }
}
