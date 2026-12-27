import Foundation

public struct TokenCount: Equatable, Sendable {
    public var usage: TokenUsage
    public var isEstimate: Bool

    public init(usage: TokenUsage, isEstimate: Bool = false) {
        self.usage = usage
        self.isEstimate = isEstimate
    }
}

public struct TokenHistory: Codable, Equatable, Sendable {
    private struct Sample: Codable, Equatable, Sendable {
        let date: Date
        let usage: TokenUsage
    }

    private static let tolerance = 0.03

    private var samples: [Sample] = []

    public init() {}

    public mutating func record(_ today: TokenUsage, at now: Date, for window: TokenWindow) {
        let oldest = window.start(endingAt: now).startOfUTCDay
        samples.removeAll { $0.date < oldest || $0.date > now }

        let spacing = max(5 * 60, window.span.duration / 200)
        if let last = samples.last, now.timeIntervalSince(last.date) < spacing { return }
        samples.append(Sample(date: now, usage: today))
    }

    public func count(
        in window: TokenWindow,
        endingAt now: Date,
        days: [Date: TokenUsage],
        firstDayRequests: Int? = nil
    ) -> TokenCount {
        let start = window.start(endingAt: now)
        let firstDay = start.startOfUTCDay
        let firstDayUsage = days[firstDay] ?? TokenUsage()

        let sameDay = samples.filter { $0.date.startOfUTCDay == firstDay }
        let before = sameDay.last { $0.date <= start } ?? Sample(date: firstDay, usage: TokenUsage())
        let after =
            sameDay.first { $0.date > start } ?? Sample(date: min(firstDay.nextUTCDay, now), usage: firstDayUsage)

        var elapsed = start.timeIntervalSince(before.date) / after.date.timeIntervalSince(before.date)
        let requests = after.usage.requests - before.usage.requests
        if let firstDayRequests, requests > 0 {
            let skipped = firstDayUsage.requests - firstDayRequests - before.usage.requests
            elapsed = min(max(Double(skipped) / Double(requests), 0), 1)
        }

        func remaining(_ tokens: KeyPath<TokenUsage, Int>) -> Int {
            let gap = Double(after.usage[keyPath: tokens] - before.usage[keyPath: tokens])
            let skipped = before.usage[keyPath: tokens] + Int((gap * elapsed).rounded())
            return max(0, firstDayUsage[keyPath: tokens] - skipped)
        }

        let usage =
            TokenUsage(input: remaining(\.input), output: remaining(\.output), requests: remaining(\.requests))
            + days.filter { $0.key > firstDay }.values.reduce(TokenUsage(), +)
        let uncertain = start == before.date ? 0 : after.usage.total - before.usage.total
        return TokenCount(usage: usage, isEstimate: Double(uncertain) > Double(usage.total) * Self.tolerance)
    }
}

extension TokenWindow {
    public func start(endingAt now: Date) -> Date { now.addingTimeInterval(-span.duration) }
}

extension Date {
    private static let utcDay: TimeInterval = 24 * 60 * 60

    public var startOfUTCDay: Date {
        Date(timeIntervalSince1970: (timeIntervalSince1970 / Self.utcDay).rounded(.down) * Self.utcDay)
    }

    public var nextUTCDay: Date { startOfUTCDay.addingTimeInterval(Self.utcDay) }
}
