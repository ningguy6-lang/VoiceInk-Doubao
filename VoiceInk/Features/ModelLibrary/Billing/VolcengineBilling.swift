// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation

enum VolcBilling {
    enum Action: String {
        case balance = "QueryBalanceAcct"
        case products = "ListBillOverviewByProd"
    }

    /// Volcengine OpenAPI v4. The credential used here is independent of speech API keys.
    static func request(_ action: Action, auth: BillingCredentials, date: Date,
                        body: Data? = nil) throws -> URLRequest {
        var request = try BillingClient.request(.doubao, path: "/",
            query: ["Action": action.rawValue, "Version": "2022-01-01"], auth: auth, body: body)
        guard let query = request.url?.query else { throw BillingError.invalidRequest }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withYear, .withMonth, .withDay, .withTime, .withTimeZone]
        iso.timeZone = .gmt
        let stamp = iso.string(from: date)
        let day = String(stamp.prefix(8))
        let region = "cn-north-1"
        let service = "billing"
        let scope = "\(day)/\(region)/\(service)/request"
        let digest = hex(SHA256.hash(data: body ?? Data()))
        var headers = [
            "content-type": "application/json", "host": BillingProvider.doubao.domain,
            "x-content-sha256": digest, "x-date": stamp,
        ]
        if !auth.sessionToken.isEmpty { headers["x-security-token"] = auth.sessionToken }
        for (name, value) in headers where name != "host" {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let names = headers.keys.sorted()
        let signed = names.joined(separator: ";")
        let canonical = names.map { "\($0):\(headers[$0]!)\n" }.joined()
        let payload = [request.httpMethod ?? "GET", "/", query, canonical, signed, digest].joined(separator: "\n")
        let stringToSign = ["HMAC-SHA256", stamp, scope, hex(SHA256.hash(data: Data(payload.utf8)))].joined(separator: "\n")
        var secret = SymmetricKey(data: Data(auth.key.utf8))
        for part in [day, region, service, "request"] {
            let code = HMAC<SHA256>.authenticationCode(for: Data(part.utf8), using: secret)
            secret = SymmetricKey(data: Data(code))
        }
        let signature = hex(HMAC<SHA256>.authenticationCode(for: Data(stringToSign.utf8), using: secret))
        request.setValue("HMAC-SHA256 Credential=\(auth.identifier)/\(scope), SignedHeaders=\(signed), Signature=\(signature)",
                         forHTTPHeaderField: "Authorization")
        return request
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// The API may return an error envelope even when HTTP itself succeeded.
    static func serviceError(_ data: Data) -> BillingError? {
        struct Envelope: Decodable {
            struct Metadata: Decodable {
                struct Failure: Decodable { let Code: String }
                let Error: Failure?
            }
            let ResponseMetadata: Metadata
        }
        guard let code = (try? JSONDecoder().decode(Envelope.self, from: data))?.ResponseMetadata.Error?.Code.lowercased()
        else { return nil }
        if code.contains("sign") || code.contains("expired") || code.contains("skew") { return .signature }
        if code.contains("accessdenied") || code.contains("forbidden") || code.contains("permission") { return .permission }
        if code.contains("accesskey") || code.contains("token") { return .credential }
        if code.contains("throttl") || code.contains("limitexceeded") { return .rateLimited }
        if code == "recordnofound" { return .noData }
        return .invalidRequest
    }
}

private struct VolcResponse<T: Decodable>: Decodable {
    let Result: T
}

extension BillingClient {
    private static func volcCurrency(_ raw: String?) throws -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        guard raw.wholeMatch(of: #/[A-Za-z]{3}/#) != nil else { throw BillingError.malformed }
        return raw.uppercased()
    }

    func volcBalance(_ auth: BillingCredentials) async throws -> BillingSection {
        struct Balance: Decodable {
            let AvailableBalance: BillingAmount
            let CashBalance, ArrearsBalance, FreezeAmount: BillingAmount?
            let Currency: String?
        }
        let response: VolcResponse<Balance> = try await fetch(VolcBilling.request(.balance, auth: auth, date: Date()))
        let balance = response.Result
        let currency = try Self.volcCurrency(balance.Currency)
        var rows = [BillingRow("当前可用余额", balance.AvailableBalance.value, currency)]
        if let cash = balance.CashBalance { rows.append(BillingRow("现金余额", cash.value, currency)) }
        if let frozen = balance.FreezeAmount, frozen.value != 0 { rows.append(BillingRow("冻结金额", frozen.value, currency)) }
        if let debt = balance.ArrearsBalance, debt.value != 0 { rows.append(BillingRow("欠费金额", debt.value, currency)) }
        return BillingSection(title: "火山引擎账户余额", rows: rows, note: "含整个云账户的资金，不代表豆包语音资源包余量。")
    }

    func volcBill(_ auth: BillingCredentials, window: BillingWindow) async throws -> BillingSection {
        struct Page: Decodable {
            struct ProductLine: Decodable {
                let BillPeriod: String
                let Product: String
                let ProductZh, CurrencySettlement, Currency: String?
                let SettlePayableAmount, PayableAmount: BillingAmount?
            }
            let List: [ProductLine]?
            let Total: Int
        }
        struct Group: Hashable {
            let product: String
            let currency: String?
        }
        var amounts: [Group: Decimal] = [:]
        var offset = 0
        var count: Int?
        repeat {
            // Only consumption; do not add refund/adjustment rows or other accounts' summary rows.
            let body = try JSONSerialization.data(withJSONObject: [
                "BillPeriod": window.month, "BillCategoryParent": ["consume"], "NeedRecordNum": 1,
                "Limit": 300, "Offset": offset,
            ], options: .sortedKeys)
            let response: VolcResponse<Page> = try await fetch(
                VolcBilling.request(.products, auth: auth, date: Date(), body: body)
            )
            let page = response.Result
            if page.Total == 0 && offset == 0 && (page.List ?? []).isEmpty { throw BillingError.noData }
            guard page.Total <= 6000, count == nil || count == page.Total, let lines = page.List,
                  !lines.isEmpty, offset + lines.count <= page.Total else { throw BillingError.incomplete }
            count = page.Total
            for line in lines {
                guard line.BillPeriod == window.month else { throw BillingError.incomplete }
                let amount: Decimal
                let currency: String?
                if let final = line.SettlePayableAmount, let unit = try Self.volcCurrency(line.CurrencySettlement) {
                    amount = final.value
                    currency = unit
                } else if let billed = line.PayableAmount {
                    amount = billed.value
                    currency = try Self.volcCurrency(line.Currency)
                } else { throw BillingError.malformed }
                let product = line.ProductZh.flatMap { $0.isEmpty ? nil : $0 } ?? line.Product
                let group = Group(product: product, currency: currency)
                let sum = amounts[group, default: 0] + amount
                guard !sum.isNaN else { throw BillingError.malformed }
                amounts[group] = sum
            }
            offset += lines.count
            if offset == page.Total { break }
            // Official billing APIs allow 5 requests per second.
            try await Task.sleep(for: .milliseconds(220))
        } while true

        var rows: [BillingRow] = []
        for (unit, entries) in Dictionary(grouping: amounts, by: { $0.key.currency }).sorted(by: {
            ($0.key ?? "") < ($1.key ?? "")
        }) {
            let total = entries.reduce(Decimal.zero) { $0 + $1.value }
            guard !total.isNaN else { throw BillingError.malformed }
            rows.append(BillingRow("消费应付合计", total, unit))
            for (group, amount) in entries.sorted(by: { $0.value > $1.value }) {
                rows.append(BillingRow(group.product, amount, group.currency))
            }
        }
        return BillingSection(title: "产品消费 · \(window.month) 北京时间", rows: rows,
                              note: "按官方产品分组，包含该凭证可见的所有产品和关联账户，不含退款和调账。当月数据可能延迟。")
    }
}
