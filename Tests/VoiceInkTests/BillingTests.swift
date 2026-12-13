// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import VoiceInk

private let sampleKey = BillingCredentials(key: "test-secret")
private let sampleDate = Date(timeIntervalSince1970: 1797064200)
private func response(_ json: String, status: Int = 200) -> (Data, Int) {
    (Data(json.utf8), status)
}

struct BillingTests {
    @Test @MainActor func onlyBuiltInServicesWithOfficialMoneyAPIsAreListed() {
        let supported = Set(BillingProvider.allCases.map(\.rawValue))
        #expect(supported.isSubset(of: Set(ProviderDescriptor.catalog.map(\.providerKey))))
        #expect(!supported.contains("Gemini"))
        #expect(BillingProvider(rawValue: "Custom") == nil)
        #expect(BillingProvider.allCases.filter(\.acceptsModelKey) == [.deepSeek, .openRouter, .deepgram])
        #expect(AppSearchIndex.results(for: "豆包 余额", library: []).first?.destination == .billing)
        #expect(AppSearchIndex.results(for: "费用", library: []).first?.page == .models)
    }

    @Test func ephemeralSessionHasNoPersistentState() {
        let config = BillingClient.configuration()
        #expect(config.urlCache == nil)
        #expect(config.httpCookieStorage == nil)
        #expect(!config.httpShouldSetCookies)
        #expect(config.urlCredentialStorage == nil)
    }

    @Test func deepSeekKeepsSmallAmountsCurrencyAndAvailability() async throws {
        let client = BillingClient { request in
            #expect(request.url?.absoluteString == "https://api.deepseek.com/user/balance")
            #expect(request.httpMethod == "GET")
            #expect(request.httpBody == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-secret")
            return response(#"""
            {"is_available":false,"balance_infos":[
            {"currency":"CNY","total_balance":"0.000001","topped_up_balance":"0","granted_balance":"0.000001"},
            {"currency":"USD","total_balance":"10.20","topped_up_balance":"10.20","granted_balance":"0"}]}
            """#)
        }
        let data = try await client.query(.deepSeek, credentials: sampleKey)
        #expect(data.count == 1)
        let report = try #require(data.first)
        #expect(report.rows.count == 6)
        #expect(report.rows.first?.formatted == "0.000001 CNY")
        #expect(report.rows.last?.formatted == "0.00 USD")
        #expect(report.note?.contains("不足") == true)
        #expect(!report.rows.contains { $0.label.contains("消费") })
    }

    @Test func openRouterCurrentKeyIsSeparateFromManagementCredits() async throws {
        let client = BillingClient { request in
            if request.url?.path == "/api/v1/key" {
                return response(#"{"data":{"usage":1.01,"usage_daily":0.01,"usage_monthly":0.1,"limit_remaining":null}}"#)
            }
            #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/credits")
            return response(#"{"data":{"total_usage":0.1,"total_credits":0.3}}"#)
        }
        let key = try await client.query(.openRouter, credentials: sampleKey)
        let account = try await client.query(.openRouter, credentials: sampleKey, routerAccount: true)
        #expect(key.first?.rows.map(\.label) == ["本月使用", "今日使用", "累计使用"])
        #expect(account.first?.rows.first?.value == Decimal(string: "0.2"))
    }

    @Test func periodsUseProviderTimezoneAndExcludeNextMonth() throws {
        let boundary = try #require(ISO8601DateFormatter().date(from: "2026-12-31T16:15:00Z"))
        #expect(BillingPeriod.current.window(now: boundary, provider: .doubao).month == "2027-01")
        #expect(BillingPeriod.current.window(now: boundary, provider: .openAI).month == "2026-12")
        let last = BillingPeriod.previous.window(now: boundary, provider: .doubao)
        #expect(last.month == "2026-12")
        #expect(last.end == boundary.addingTimeInterval(-900))
    }

    @Test func openAICollectsAllPagesAndSeparatesCurrencies() async throws {
        let client = BillingClient { request in
            let url = try #require(request.url)
            #expect(url.host == "api.openai.com")
            #expect(url.path == "/v1/organization/costs")
            #expect(url.query?.contains("end_time=1797064200") == true)
            if url.query?.contains("page=") == true {
                #expect(url.query?.contains("page=a%2Bb%26c") == true)
                return response(#"""
                {"data":[{"results":[{"amount":{"value":0.20,"currency":"USD"}},
                {"amount":{"value":4.00,"currency":"eur"}}]}],"has_more":false,"next_page":null}
                """#)
            }
            return response(#"{"data":[{"results":[{"amount":{"value":0.1,"currency":"usd"}}]}],"has_more":true,"next_page":"a+b&c"}"#)
        }
        let result = try await client.query(.openAI, credentials: sampleKey, now: sampleDate)
        #expect(result.first?.rows.map(\.formatted) == ["4.00 EUR", "0.30 USD"])
    }

    @Test func incompleteBillsNeverAppearAsPartialTotals() async {
        for cursor in ["null", #""never-changing""#] {
            let client = BillingClient { _ in
                response(#"{"data":[{"results":[{"amount":{"value":42,"currency":"usd"}}]}],"has_more":true,"next_page":\#(cursor)}"#)
            }
            await #expect(throws: BillingError.incomplete) {
                _ = try await client.query(.openAI, credentials: sampleKey)
            }
        }
        let empty = BillingClient { _ in response(#"{"data":[],"has_more":false}"#) }
        await #expect(throws: BillingError.noData) {
            _ = try await empty.query(.openAI, credentials: sampleKey)
        }
    }

    @Test func claudeFractionalCentsBecomeDollars() async throws {
        let client = BillingClient { request in
            #expect(request.url?.path == "/v1/organizations/analytics/cost")
            #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "analytics-usage-cost-2026-08-24")
            #expect(request.value(forHTTPHeaderField: "x-api-key") == "test-secret")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            return response(#"{"data":[{"cost":{"amount":"123.456","currency":"USD"}}],"has_more":false}"#)
        }
        let result = try await client.query(.anthropic, credentials: sampleKey)
        #expect(result.first?.rows.first?.formatted == "1.23456 USD")
    }

    @Test func volcengineSignedGETMatchesIndependentHMACFixture() throws {
        let auth = BillingCredentials(key: "test-secret", identifier: "example")
        let request = try VolcBilling.request(.balance, auth: auth, date: sampleDate)
        #expect(request.url?.absoluteString == "https://open.volcengineapi.com/?Action=QueryBalanceAcct&Version=2022-01-01")
        #expect(request.value(forHTTPHeaderField: "X-Date") == "20261212T083000Z")
        #expect(request.value(forHTTPHeaderField: "Authorization") ==
                "HMAC-SHA256 Credential=example/20261212/cn-north-1/billing/request, SignedHeaders=content-type;host;x-content-sha256;x-date, Signature=e7dc51c94e4183dc641c7020714b08914abf64a02e3d69898a4c9a7670ccc98a")
    }

    @Test func volcengineKeepsReadGrantsIndependentAndNeverSendsSecret() async throws {
        let client = BillingClient { request in
            #expect(request.url?.host == "open.volcengineapi.com")
            #expect(request.value(forHTTPHeaderField: "X-Security-Token") == "short-lived")
            #expect(!String(describing: request.allHTTPHeaderFields).contains("test-secret"))
            if request.httpMethod == "GET" {
                return response(#"{"Result":{"AvailableBalance":"17.53","CashBalance":"18.00"}}"#)
            }
            #expect(request.httpMethod == "POST")
            let body = try #require(request.httpBody)
            let params = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(params["BillPeriod"] as? String == "2026-11")
            #expect(params["BillCategoryParent"] as? [String] == ["consume"])
            #expect(params["NeedRecordNum"] as? Int == 1)
            return response(#"{"ResponseMetadata":{"Error":{"Code":"AccessDenied","Message":"secret text"}}}"#)
        }
        let auth = BillingCredentials(key: "test-secret", identifier: "example", sessionToken: "short-lived")
        let result = try await client.query(.doubao, credentials: auth, period: .previous, now: sampleDate)
        #expect(result.first?.rows.first?.value == Decimal(string: "17.53"))
        #expect(result.last?.error == .permission)
        #expect(result.last?.rows.isEmpty == true)
    }

    @Test func volcengineGroupsPagedBillsByProductAndSettlementCurrency() async throws {
        let client = BillingClient { request in
            if request.httpMethod == "GET" { return response("{}", status: 403) }
            let body = try #require(request.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            if json["Offset"] as? Int == 0 {
                return response(#"""
                {"Result":{"Total":3,"List":[{"BillPeriod":"2026-12","Product":"voice","ProductZh":"语音",
                "CurrencySettlement":"CNY","SettlePayableAmount":"0.4","Currency":"USD","PayableAmount":"0.055"}]}}
                """#)
            }
            #expect(json["Offset"] as? Int == 1)
            return response(#"""
            {"Result":{"Total":3,"List":[
            {"BillPeriod":"2026-12","Product":"voice","ProductZh":"语音","Currency":"CNY","PayableAmount":"3.2"},
            {"BillPeriod":"2026-12","Product":"cloud","Currency":"USD","PayableAmount":"1"}]}}
            """#)
        }
        let auth = BillingCredentials(key: "test-secret", identifier: "example")
        let result = try await client.query(.doubao, credentials: auth, now: sampleDate)
        #expect(result.first?.error == .permission)
        #expect(result.last?.rows.map(\.formatted) == ["3.60 CNY", "3.60 CNY", "1.00 USD", "1.00 USD"])
        #expect(result.last?.rows.map(\.label) == ["消费应付合计", "语音", "消费应付合计", "cloud"])
    }

    @Test func invalidInputBlockedBeforeTransport() async {
        let client = BillingClient { _ in
            Issue.record("Unexpected network request")
            return response("{}")
        }
        for id in ["../other", "a?key=x", "not a team", "https://example.org"] {
            await #expect(throws: BillingError.identifier) {
                _ = try await client.query(.xAI, credentials: .init(key: "dummy", identifier: id))
            }
        }
        await #expect(throws: BillingError.credential) {
            _ = try await client.query(.deepSeek, credentials: .init(key: "a\r\nOther: header"))
        }
        await #expect(throws: BillingError.identifier) {
            _ = try await client.query(.doubao, credentials: sampleKey)
        }
    }

    @Test func failedOrTruncatedBillsNeverReplaceTheCurrentBalance() async throws {
        let client = BillingClient { request in
            if request.httpMethod == "GET" { return response(#"{"total":{"val":"500"}}"#) }
            return response(#"{"timeSeries":[{"dataPoints":[{"values":[3.25]}]}],"limitReached":true}"#)
        }
        let result = try await client.query(.xAI, credentials: .init(key: "dummy", identifier: "team1"))
        #expect(result.first?.rows.first?.formatted == "5.00 USD")
        #expect(result.last?.error == .incomplete)
        #expect(result.last?.rows.isEmpty == true)
    }

    @Test func aWrongBillPeriodIsNeverPresentedAsTheRequestedMonth() async throws {
        let client = BillingClient { request in
            if request.httpMethod == "GET" { return response(#"{"Result":{"AvailableBalance":"10","Currency":""}}"#) }
            return response(#"""
            {"Result":{"Total":1,"List":[
            {"BillPeriod":"2026-10","Product":"voice","PayableAmount":"2","Currency":"CNY"}]}}
            """#)
        }
        let result = try await client.query(.doubao, credentials: .init(key: "secret", identifier: "test"), now: sampleDate)
        #expect(result.first?.rows.first?.formatted == "10.00 （账户币种）")
        #expect(result.last?.error == .incomplete)
    }

    @Test func deepgramProjectMustBeUnambiguous() async throws {
        let multi = BillingClient { _ in
            response(#"{"projects":[{"project_id":"left"},{"project_id":"right"}]}"#)
        }
        await #expect(throws: BillingError.projectRequired) {
            _ = try await multi.query(.deepgram, credentials: sampleKey)
        }
        let single = BillingClient { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Token test-secret")
            if request.url?.path == "/v1/projects" {
                return response(#"{"projects":[{"project_id":"one"}]}"#)
            }
            #expect(request.url?.path == "/v1/projects/one/balances")
            return response(#"{"balances":[{"amount":2,"units":"usd"},{"amount":0.5,"units":"USD"}]}"#)
        }
        let report = try await single.query(.deepgram, credentials: sampleKey)
        #expect(report.first?.rows.first?.formatted == "2.50 USD")
    }

    @Test func apiErrorsDoNotEchoServerMessagesOrHeaders() async {
        let cases: [(Int, BillingError)] = [(302, .redirect), (401, .credential), (403, .permission),
                                            (429, .rateLimited), (500, .unavailable)]
        for (status, failure) in cases {
            let client = BillingClient { _ in response(#"{"detail":"test-secret"}"#, status: status) }
            await #expect(throws: failure) {
                _ = try await client.query(.openRouter, credentials: sampleKey)
            }
            #expect(!failure.localizedDescription.contains("test-secret"))
        }
    }

    @Test func malformedAmountsAreNotCoercedToZero() async {
        for value in ["", "NaN", "1.2 other", "USD 5", "00.0.0"] {
            let client = BillingClient { _ in response(#"{"data":{"usage":"\#(value)"}}"#) }
            await #expect(throws: BillingError.malformed) {
                _ = try await client.query(.openRouter, credentials: sampleKey)
            }
        }
    }

    @Test func mistralDistinguishesSpendFromLimits() async throws {
        let client = BillingClient { request in
            #expect(request.value(forHTTPHeaderField: "x-api-key") == "test-secret")
            #expect(request.httpMethod == "GET")
            return response(#"{"limits":{"currency":"EUR","completion":{"total_usage":7,"usage":5,"usage_limit":10}}}"#)
        }
        let result = try await client.query(.mistral, credentials: sampleKey)
        #expect(result.first?.rows.map(\.formatted) == ["7.00 EUR", "10.00 EUR"])
    }

    @Test func sonioxSeparatesPrepaidBalanceAndInvoiceUsage() async throws {
        let client = BillingClient { request in
            if request.url?.path == "/v1/organization/balance" {
                return response(#"{"available_balance_usd":"0","free_balance_usd":"0","used_balance_usd":"10","invoice_billing_enabled":true}"#)
            }
            #expect(request.url?.query == "month=2026-11")
            return response(#"""
            {"month":"2026-11","usage_usd":"2.454","api_usage_usd":"2.00",
            "free_usage_usd":"0.20","invoiced_usage_usd":"2.254"}
            """#)
        }
        let result = try await client.query(.soniox, credentials: sampleKey, period: .previous, now: sampleDate)
        #expect(result.first?.note?.contains("发票") == true)
        #expect(result.last?.rows.map(\.formatted) == ["2.454 USD", "2.00 USD", "0.20 USD", "2.254 USD"])
    }

    @Test func xAICentsAndUSDDailySeriesHaveDifferentUnits() async throws {
        let client = BillingClient { request in
            if request.httpMethod == "GET" {
                #expect(request.url?.path == "/v1/billing/teams/team1/prepaid/balance")
                return response(#"{"total":{"val":"-1000"}}"#)
            }
            let body = try #require(request.httpBody)
            #expect(String(decoding: body, as: UTF8.self).contains(#""usd""#))
            return response(#"{"timeSeries":[{"dataPoints":[{"values":[0.11]},{"values":[0.22]}]}],"limitReached":false}"#)
        }
        let result = try await client.query(.xAI, credentials: .init(key: "dummy", identifier: "team1"))
        #expect(result.first?.rows.first?.formatted == "-10.00 USD")
        #expect(result.last?.rows.first?.formatted == "0.33 USD")
    }
}
