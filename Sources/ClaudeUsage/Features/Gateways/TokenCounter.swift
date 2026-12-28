import Foundation
import UsageCore

struct TokenCounter: Sendable {
    let client: any TokenUsageFetching

    func timeline(
        _ window: TokenWindow,
        endingAt now: Date,
        at baseURL: URL,
        apiKey: String,
        history: inout TokenHistory
    ) async throws -> TokenTimeline {
        let start = window.start(endingAt: now)
        let granularity = TokenTimeline.granularity(for: window)

        let days: [Date: TokenUsage]
        do {
            days = try await client.dailyUsage(at: baseURL, apiKey: apiKey, from: start, to: now)
        } catch GatewayError.forbidden {
            switch try await client.loggedUsage(at: baseURL, apiKey: apiKey, from: start, to: now) {
            case .counted(let usage, let events):
                if !events.isEmpty || usage.total == 0 {
                    return TokenTimeline.fromEvents(events, window: window, endingAt: now)
                }
                let syntheticDays = [now.startOfUTCDay: usage]
                let firstDayUsage = start.startOfUTCDay == now.startOfUTCDay ? usage : TokenUsage()
                return history.timeline(
                    in: window,
                    endingAt: now,
                    days: syntheticDays,
                    firstDayUsageOverride: firstDayUsage
                )
            case .tooMany:
                throw GatewayError.tooManyRequests
            }
        }

        let todayUsage = days[now.startOfUTCDay] ?? TokenUsage()
        history.record(todayUsage, at: now, for: window)

        if granularity.isSubDay {
            let logged = try? await client.loggedUsage(at: baseURL, apiKey: apiKey, from: start, to: now)
            if case .counted(let usage, let events) = logged,
                Self.canUseLoggedEvents(
                    usage: usage,
                    events: events,
                    todayUsage: todayUsage,
                    window: window,
                    endingAt: now,
                    history: history
                )
            {
                return TokenTimeline.fromEvents(events, window: window, endingAt: now)
            }

            let baseCount = history.count(in: window, endingAt: now, days: days)
            if baseCount.isEstimate {
                let endOfFirstDay = min(start.nextUTCDay, now)
                if endOfFirstDay < now, case .tooMany = logged {
                    switch try? await client.loggedUsage(at: baseURL, apiKey: apiKey, from: start, to: endOfFirstDay) {
                    case .counted(let firstDayUsage, _):
                        let rawFirstDay = days[start.startOfUTCDay]?.total ?? 0
                        if firstDayUsage.total > 0 || rawFirstDay == 0 {
                            return history.timeline(
                                in: window,
                                endingAt: now,
                                days: days,
                                firstDayUsageOverride: firstDayUsage
                            )
                        }
                    case .tooMany(let requests):
                        return history.timeline(in: window, endingAt: now, days: days, firstDayRequests: requests)
                    case nil:
                        break
                    }
                } else if case .tooMany(let requests) = logged {
                    return history.timeline(in: window, endingAt: now, days: days, firstDayRequests: requests)
                }
            }

            return history.timeline(in: window, endingAt: now, days: days)
        }

        let baseCount = history.count(in: window, endingAt: now, days: days)
        guard baseCount.isEstimate else {
            return history.timeline(in: window, endingAt: now, days: days)
        }

        let endOfFirstDay = min(start.nextUTCDay, now)
        switch try? await client.loggedUsage(at: baseURL, apiKey: apiKey, from: start, to: endOfFirstDay) {
        case .counted(let firstDayUsage, _):
            let rawFirstDay = days[start.startOfUTCDay]?.total ?? 0
            if firstDayUsage.total > 0 || rawFirstDay == 0 {
                return history.timeline(
                    in: window,
                    endingAt: now,
                    days: days,
                    firstDayUsageOverride: firstDayUsage
                )
            }
            return history.timeline(in: window, endingAt: now, days: days)
        case .tooMany(let requests):
            return history.timeline(in: window, endingAt: now, days: days, firstDayRequests: requests)
        case nil:
            return history.timeline(in: window, endingAt: now, days: days)
        }
    }

    private static func canUseLoggedEvents(
        usage: TokenUsage,
        events: [TokenLogEvent],
        todayUsage: TokenUsage,
        window: TokenWindow,
        endingAt now: Date,
        history: TokenHistory
    ) -> Bool {
        if !events.isEmpty { return true }
        // Rows existed but had no parseable timestamps.
        if usage.total > 0 { return false }
        // Guard against gateways where spend logs are disabled while daily activity still counts tokens.
        if window.span.duration >= 24 * 3600 && todayUsage.total > 0 { return false }
        let start = window.start(endingAt: now)
        if history.observedDelta(since: start, endingAt: now, todayUsage: todayUsage) > 0 { return false }
        return true
    }
}
