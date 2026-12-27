import Foundation
import UsageCore

enum GatewayError: LocalizedError, Sendable {
    case missingKey
    case unauthorized
    case forbidden
    case unsupported
    case tooManyRequests
    case http(status: Int)
    case undecodable

    var errorDescription: String? {
        switch self {
        case .missingKey: "API key missing"
        case .unauthorized: "API key rejected"
        case .forbidden: "API key can't read usage"
        case .unsupported: "Gateway not found"
        case .tooManyRequests: "Too many requests for this key"
        case .http(let status): "Gateway error (HTTP \(status))"
        case .undecodable: "Unexpected response"
        }
    }
}

enum LoggedUsage: Equatable, Sendable {
    case counted(TokenUsage)
    case tooMany(requests: Int?)
}

protocol TokenUsageFetching: Sendable {
    func dailyUsage(at baseURL: URL, apiKey: String, from start: Date, to end: Date) async throws -> [Date: TokenUsage]

    func loggedUsage(at baseURL: URL, apiKey: String, from start: Date, to end: Date) async throws -> LoggedUsage
}

struct GatewayUsageClient: TokenUsageFetching {
    private static let pageSize = 1000

    private static let countLimit = 10_000

    var session: URLSession = .shared

    func dailyUsage(
        at baseURL: URL,
        apiKey: String,
        from start: Date,
        to end: Date
    ) async throws -> [Date: TokenUsage] {
        let gateway = Connection(baseURL: baseURL, apiKey: apiKey, session: session)
        let dates = Self.formatter("yyyy-MM-dd")
        var days: [Date: TokenUsage] = [:]
        var page = 1

        while true {
            let response: DailyActivity = try await gateway.get(
                "user/daily/activity",
                query: [
                    "start_date": dates.string(from: start),
                    "end_date": dates.string(from: end),
                    "page": String(page),
                    "page_size": String(Self.pageSize),
                ]
            )
            for day in response.results {
                guard let date = dates.date(from: day.date) else { throw GatewayError.undecodable }
                days[date, default: TokenUsage()] =
                    days[date, default: TokenUsage()]
                    + TokenUsage(
                        input: day.metrics.inputTokens,
                        output: day.metrics.outputTokens,
                        requests: day.metrics.requests ?? 0
                    )
            }
            guard response.metadata.hasMore == true else { return days }
            page += 1
        }
    }

    func loggedUsage(at baseURL: URL, apiKey: String, from start: Date, to end: Date) async throws -> LoggedUsage {
        let gateway = Connection(baseURL: baseURL, apiKey: apiKey, session: session)
        let times = Self.formatter("yyyy-MM-dd HH:mm:ss")

        func log(rows: Int) async throws -> RequestLog {
            try await gateway.get(
                "spend/logs/v2",
                query: [
                    "start_date": times.string(from: start),
                    "end_date": times.string(from: end),
                    "page_size": String(rows),
                ]
            )
        }

        var requests = try await log(rows: 1)
        if requests.total <= Self.pageSize { requests = try await log(rows: Self.pageSize) }
        guard requests.total <= Self.pageSize else {
            return .tooMany(requests: requests.total < Self.countLimit ? requests.total : nil)
        }

        let usage = requests.data.reduce(TokenUsage()) {
            $0 + TokenUsage(input: $1.inputTokens ?? 0, output: $1.outputTokens ?? 0, requests: 1)
        }
        return .counted(usage)
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        return formatter
    }

    private struct DailyActivity: Decodable {
        struct Day: Decodable {
            let date: String
            let metrics: Metrics
        }

        struct Metrics: Decodable {
            let inputTokens: Int
            let outputTokens: Int
            let requests: Int?

            enum CodingKeys: String, CodingKey {
                case inputTokens = "prompt_tokens"
                case outputTokens = "completion_tokens"
                case requests = "api_requests"
            }
        }

        struct Metadata: Decodable {
            let hasMore: Bool?

            enum CodingKeys: String, CodingKey {
                case hasMore = "has_more"
            }
        }

        let results: [Day]
        let metadata: Metadata
    }

    private struct RequestLog: Decodable {
        struct Request: Decodable {
            let inputTokens: Int?
            let outputTokens: Int?

            enum CodingKeys: String, CodingKey {
                case inputTokens = "prompt_tokens"
                case outputTokens = "completion_tokens"
            }
        }

        let data: [Request]
        let total: Int
    }
}

private struct Connection {
    let baseURL: URL
    let apiKey: String
    let session: URLSession

    func get<Response: Decodable>(_ path: String, query: [String: String]) async throws -> Response {
        let url = baseURL.appending(path: path)
            .appending(queryItems: query.map { URLQueryItem(name: $0.key, value: $0.value) })
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }

        switch http.statusCode {
        case 200..<300: break
        case 401: throw GatewayError.unauthorized
        case 403: throw GatewayError.forbidden
        case 404: throw GatewayError.unsupported
        default: throw GatewayError.http(status: http.statusCode)
        }

        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw GatewayError.undecodable
        }
    }
}
