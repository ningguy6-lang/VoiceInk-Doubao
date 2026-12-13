// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

private final class BillingRedirectBlocker: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct BillingClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    private let transport: Transport

    init(transport: @escaping Transport = { try await Self.send($0) }) {
        self.transport = transport
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.waitsForConnectivity = false
        return config
    }

    private static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let session = URLSession(configuration: configuration(), delegate: BillingRedirectBlocker(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw BillingError.malformed }
            return (data, http.statusCode)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw error.code == .timedOut ? BillingError.timeout : BillingError.offline
        }
    }

    func query(_ provider: BillingProvider, credentials: BillingCredentials, period: BillingPeriod = .current,
               routerAccount: Bool = false, now: Date = Date()) async throws -> [BillingSection] {
        let auth = try credentials.validated(for: provider)
        let window = period.window(now: now, provider: provider)
        let sections: [BillingSection]
        switch provider {
        case .deepSeek:
            sections = [try await deepSeek(auth)]
        case .openRouter:
            sections = [try await openRouter(auth, account: routerAccount)]
        case .deepgram:
            sections = [try await deepgram(auth)]
        case .openAI, .anthropic:
            sections = [try await organizationCost(provider, auth: auth, window: window)]
        case .mistral:
            sections = [try await mistral(auth)]
        case .doubao:
            sections = try await pair(
                "火山引擎账户余额", "产品消费 · \(window.month)",
                balance: { try await volcBalance(auth) }, cost: { try await volcBill(auth, window: window) }
            )
        case .soniox:
            sections = try await pair(
                "组织预付余额", "组织费用 · \(window.month)",
                balance: { try await sonioxBalance(auth) }, cost: { try await sonioxCost(auth, window: window) }
            )
        case .xAI:
            sections = try await pair(
                "团队预付余额", "团队费用 · \(window.month)",
                balance: { try await xAIBalance(auth) }, cost: { try await xAICost(auth, window: window) }
            )
        }
        try Task.checkCancellation()
        return sections
    }

    // Balance and cost may need different read permissions. Show a partial result
    // explicitly and never substitute zero for a missing response.
    private func pair(_ first: String, _ second: String,
                      balance: () async throws -> BillingSection,
                      cost: () async throws -> BillingSection) async throws -> [BillingSection] {
        func section(_ name: String, _ operation: () async throws -> BillingSection) async throws -> BillingSection {
            do { return try await operation() }
            catch let error as BillingError {
                return BillingSection(title: name, error: error)
            }
        }
        let current = try await section(first, balance)
        try Task.checkCancellation()
        if let error = current.error, [.credential, .redirect, .rateLimited, .offline, .timeout, .signature].contains(error) {
            throw error
        }
        let bill = try await section(second, cost)
        if let error = current.error, error == bill.error { throw error }
        return [current, bill]
    }

    static func request(_ provider: BillingProvider, path: String, query: [String: String] = [:],
                        auth: BillingCredentials, body: Data? = nil) throws -> URLRequest {
        var url = URLComponents()
        url.scheme = "https"
        url.host = provider.domain
        url.path = path
        if !query.isEmpty {
            url.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) }
            // A literal '+' in an opaque pagination cursor must survive form decoding.
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let endpoint = url.url, endpoint.host == provider.domain else { throw BillingError.invalidRequest }
        var request = URLRequest(url: endpoint)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        switch provider {
        case .doubao: break // Signed locally using HMAC. Never send the secret key.
        case .mistral, .anthropic:
            request.setValue(auth.key, forHTTPHeaderField: "x-api-key")
        case .deepgram:
            request.setValue("Token \(auth.key)", forHTTPHeaderField: "Authorization")
        default:
            request.setValue("Bearer \(auth.key)", forHTTPHeaderField: "Authorization")
        }
        if provider == .anthropic {
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            request.setValue("analytics-usage-cost-2026-08-24", forHTTPHeaderField: "anthropic-beta")
        }
        return request
    }

    func fetch<T: Decodable>(_ request: URLRequest) async throws -> T {
        try Task.checkCancellation()
        let (data, status) = try await transport(request)
        try Task.checkCancellation()
        if (300..<400).contains(status) { throw BillingError.redirect }
        if status == 429 { throw BillingError.rateLimited }
        if request.url?.host == BillingProvider.doubao.domain, let error = VolcBilling.serviceError(data) {
            throw error
        }
        switch status {
        case 200...299: break
        case 401: throw BillingError.credential
        case 403: throw BillingError.permission
        case 400...499: throw BillingError.invalidRequest
        default: throw BillingError.unavailable
        }
        guard data.count <= 8 * 1024 * 1024 else { throw BillingError.incomplete }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw BillingError.malformed }
    }
}
