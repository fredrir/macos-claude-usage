import Foundation
import UsageCore

struct TokenCounter: Sendable {
    let client: any TokenUsageFetching

    func count(
        _ window: TokenWindow,
        endingAt now: Date,
        at baseURL: URL,
        apiKey: String,
        history: inout TokenHistory
    ) async throws -> TokenCount {
        let start = window.start(endingAt: now)

        let days: [Date: TokenUsage]
        do {
            days = try await client.dailyUsage(at: baseURL, apiKey: apiKey, from: start, to: now)
        } catch GatewayError.forbidden {
            switch try await client.loggedUsage(at: baseURL, apiKey: apiKey, from: start, to: now) {
            case .counted(let usage): return TokenCount(usage: usage)
            case .tooMany: throw GatewayError.tooManyRequests
            }
        }

        history.record(days[now.startOfUTCDay] ?? TokenUsage(), at: now, for: window)
        let count = history.count(in: window, endingAt: now, days: days)
        guard count.isEstimate else { return count }

        let endOfFirstDay = min(start.nextUTCDay, now)
        switch try? await client.loggedUsage(at: baseURL, apiKey: apiKey, from: start, to: endOfFirstDay) {
        case .counted(let usage):
            return TokenCount(usage: days.filter { $0.key > start }.values.reduce(usage, +))
        case .tooMany(let requests):
            return history.count(in: window, endingAt: now, days: days, firstDayRequests: requests)
        case nil:
            return count
        }
    }
}
