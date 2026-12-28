import Foundation

actor InboxReadClient {
    private let token: String
    private let session: URLSession
    private let baseURL = URL(string: "https://slack.com/api")!
    private let decoder: JSONDecoder

    init(token: String, configuration: URLSessionConfiguration = .ephemeral) {
        self.token = token
        let cfg = configuration
        cfg.timeoutIntervalForRequest = 20
        self.session = URLSession(configuration: cfg, delegate: InboxNoRedirect(), delegateQueue: nil)
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        self.decoder = d
    }

    func authTest() async throws -> SlackAuthTestResponse {
        try await call("auth.test", query: [:])
    }

    /// One page of a thread's replies (Slack also returns the parent).
    func conversationsReplies(channel: String, ts: String, cursor: String?) async throws -> SlackHistoryResponse {
        var q: [String: String] = ["channel": channel, "ts": ts, "limit": "15"]
        if let cursor { q["cursor"] = cursor }
        return try await call("conversations.replies", query: q)
    }

    private func call<T: Decodable>(_ method: String, query: [String: String]) async throws -> T {
        var comp = URLComponents(url: baseURL.appendingPathComponent(method), resolvingAgainstBaseURL: false)!
        comp.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        var req = URLRequest(url: comp.url!)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        return try await executeWithRetry(req)
    }

    private func executeWithRetry<T: Decodable>(_ req: URLRequest) async throws -> T {
        for attempt in 0..<2 {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw SlackAPIError.http(-1, "no HTTP response")
            }
            if http.statusCode == 429 {
                let retry = Int(http.value(forHTTPHeaderField: "Retry-After") ?? "2") ?? 2
                if attempt == 0 {
                    guard (0...10).contains(retry) else { throw SlackAPIError.http(429, "Try again in \(retry) seconds.") }; try await Task.sleep(nanoseconds: UInt64(retry) * 1_000_000_000)
                    continue
                }
                throw SlackAPIError.http(429, "rate limited")
            }
            guard (200..<300).contains(http.statusCode) else {
                let body = "Request failed"
                throw SlackAPIError.http(http.statusCode, body)
            }
            do {
                return try decoder.decode(T.self, from: data)
            } catch {
                throw SlackAPIError.decode(error.localizedDescription)
            }
        }
        throw SlackAPIError.http(-2, "retry exhausted")
    }
}
