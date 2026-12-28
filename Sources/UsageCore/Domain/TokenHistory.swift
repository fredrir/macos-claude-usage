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
        let (firstUsage, uncertain) = firstDayEstimate(
            start: start,
            endingAt: now,
            days: days,
            firstDayRequests: firstDayRequests
        )

        let usage = firstUsage + days.filter { $0.key > firstDay }.values.reduce(TokenUsage(), +)
        return TokenCount(usage: usage, isEstimate: Double(uncertain) > Double(usage.total) * Self.tolerance)
    }

    public func firstDayUsage(
        in window: TokenWindow,
        endingAt now: Date,
        days: [Date: TokenUsage],
        firstDayRequests: Int? = nil
    ) -> TokenUsage {
        firstDayEstimate(
            start: window.start(endingAt: now),
            endingAt: now,
            days: days,
            firstDayRequests: firstDayRequests
        ).usage
    }

    public func observedDelta(
        since start: Date,
        endingAt now: Date,
        todayUsage: TokenUsage
    ) -> Int {
        let today = now.startOfUTCDay
        guard let earliestInWindow = samples.first(where: { $0.date.startOfUTCDay == today && $0.date >= start }) else {
            return 0
        }
        return max(0, todayUsage.total - earliestInWindow.usage.total)
    }

    public func timeline(
        in window: TokenWindow,
        endingAt now: Date,
        days: [Date: TokenUsage],
        firstDayRequests: Int? = nil,
        firstDayUsageOverride: TokenUsage? = nil,
        timeZone: TimeZone = .current
    ) -> TokenTimeline {
        let start = window.start(endingAt: now)
        let granularity = TokenTimeline.granularity(for: window)

        if !granularity.isSubDay {
            let estimate = firstDayEstimate(
                start: start,
                endingAt: now,
                days: days,
                firstDayRequests: firstDayRequests
            )
            let firstUsage = firstDayUsageOverride ?? estimate.usage
            let totalUsage = firstUsage + days.filter { $0.key > start.startOfUTCDay }.values.reduce(TokenUsage(), +)
            let isEstimate =
                firstDayUsageOverride == nil && Double(estimate.uncertain) > Double(totalUsage.total) * Self.tolerance
            return TokenTimeline.fromDailyUsage(
                days,
                firstDayUsage: firstUsage,
                firstDayIsEstimate: isEstimate,
                window: window,
                endingAt: now
            )
        }

        let slots = TokenTimeline.slots(from: start, to: now, granularity: granularity, timeZone: timeZone)
        let firstDay = start.startOfUTCDay
        let lastDay = now.startOfUTCDay

        let estimate = firstDayEstimate(
            start: start,
            endingAt: now,
            days: days,
            firstDayRequests: firstDayRequests
        )
        let resolvedFirstDayUsage = firstDayUsageOverride ?? estimate.usage
        let resolvedTotalUsage =
            resolvedFirstDayUsage + days.filter { $0.key > firstDay }.values.reduce(TokenUsage(), +)
        let totalIsEstimate =
            firstDayUsageOverride == nil
            && Double(estimate.uncertain) > Double(resolvedTotalUsage.total) * Self.tolerance

        // Build per-UTC-day monotonic cumulative curves so we can interpolate cleanly across sub-day slots.
        var dayCurves: [(day: Date, total: TokenUsage, anchors: [Sample])] = []
        var dayCursor = firstDay
        while dayCursor <= lastDay {
            let dayEnd = min(dayCursor.nextUTCDay, now)
            let rawTotal = days[dayCursor] ?? TokenUsage()
            let dayTotal =
                dayCursor == firstDay
                ? TokenUsage(
                    input: max(rawTotal.input, resolvedFirstDayUsage.input),
                    output: max(rawTotal.output, resolvedFirstDayUsage.output),
                    requests: max(rawTotal.requests, resolvedFirstDayUsage.requests)
                )
                : rawTotal

            var anchors: [Sample] = [Sample(date: dayCursor, usage: TokenUsage())]
            var previous = TokenUsage()
            for sample in samples where sample.date.startOfUTCDay == dayCursor && sample.date > dayCursor
                && sample.date < dayEnd
            {
                let clamped = TokenUsage(
                    input: min(max(sample.usage.input, previous.input), dayTotal.input),
                    output: min(max(sample.usage.output, previous.output), dayTotal.output),
                    requests: min(max(sample.usage.requests, previous.requests), dayTotal.requests)
                )
                anchors.append(Sample(date: sample.date, usage: clamped))
                previous = clamped
            }
            anchors.append(Sample(date: dayEnd, usage: dayTotal))

            if dayCursor == firstDay {
                let skippedAtStart = TokenUsage(
                    input: max(0, dayTotal.input - resolvedFirstDayUsage.input),
                    output: max(0, dayTotal.output - resolvedFirstDayUsage.output),
                    requests: max(0, dayTotal.requests - resolvedFirstDayUsage.requests)
                )
                anchors = Self.pinning(anchor: Sample(date: start, usage: skippedAtStart), in: anchors)
            }

            dayCurves.append((day: dayCursor, total: dayTotal, anchors: anchors))
            dayCursor = dayCursor.nextUTCDay
        }

        func cumulative(at date: Date, metric: KeyPath<TokenUsage, Int>) -> Double {
            var sum = 0.0
            for curve in dayCurves {
                let dayEnd = min(curve.day.nextUTCDay, now)
                if date >= dayEnd {
                    sum += Double(curve.total[keyPath: metric])
                } else if date <= curve.day {
                    break
                } else {
                    sum += Self.interpolate(at: date, in: curve.anchors, metric: metric)
                    break
                }
            }
            return sum
        }

        func distribute(_ metric: KeyPath<TokenUsage, Int>) -> [Int] {
            let base = cumulative(at: start, metric: metric)
            let exactTotal = resolvedTotalUsage[keyPath: metric]
            var previousRounded = 0
            var values: [Int] = []
            values.reserveCapacity(slots.count)

            for (index, slot) in slots.enumerated() {
                let rounded: Int
                if index == slots.count - 1 {
                    rounded = exactTotal
                } else {
                    let raw = cumulative(at: slot.end, metric: metric) - base
                    rounded = min(max(Int(raw.rounded()), previousRounded), exactTotal)
                }
                values.append(max(0, rounded - previousRounded))
                previousRounded = rounded
            }
            return values
        }

        let inputs = distribute(\.input)
        let outputs = distribute(\.output)
        let requests = distribute(\.requests)

        let buckets = slots.indices.map { index in
            TokenTimeline.Bucket(
                start: slots[index].start,
                end: slots[index].end,
                usage: TokenUsage(input: inputs[index], output: outputs[index], requests: requests[index])
            )
        }

        return TokenTimeline(
            window: window,
            start: start,
            end: now,
            granularity: granularity,
            buckets: buckets,
            total: TokenCount(usage: resolvedTotalUsage, isEstimate: totalIsEstimate),
            isInterpolated: resolvedTotalUsage.total > 0
        )
    }

    private func firstDayEstimate(
        start: Date,
        endingAt now: Date,
        days: [Date: TokenUsage],
        firstDayRequests: Int?
    ) -> (usage: TokenUsage, uncertain: Int) {
        let firstDay = start.startOfUTCDay
        let firstDayUsage = days[firstDay] ?? TokenUsage()

        let sameDay = samples.filter { $0.date.startOfUTCDay == firstDay }
        let before = sameDay.last { $0.date <= start } ?? Sample(date: firstDay, usage: TokenUsage())
        let after =
            sameDay.first { $0.date > start } ?? Sample(date: min(firstDay.nextUTCDay, now), usage: firstDayUsage)

        let span = after.date.timeIntervalSince(before.date)
        var elapsed = span > 0 ? start.timeIntervalSince(before.date) / span : 0
        let requests = after.usage.requests - before.usage.requests
        if let firstDayRequests, requests > 0 {
            let skipped = firstDayUsage.requests - firstDayRequests - before.usage.requests
            elapsed = min(max(Double(skipped) / Double(requests), 0), 1)
        }
        elapsed = min(max(elapsed, 0), 1)

        func remaining(_ tokens: KeyPath<TokenUsage, Int>) -> Int {
            let gap = Double(after.usage[keyPath: tokens] - before.usage[keyPath: tokens])
            let skipped = before.usage[keyPath: tokens] + Int((gap * elapsed).rounded())
            return max(0, firstDayUsage[keyPath: tokens] - skipped)
        }

        let usage = TokenUsage(
            input: remaining(\.input),
            output: remaining(\.output),
            requests: remaining(\.requests)
        )
        let uncertain = start == before.date ? 0 : max(0, after.usage.total - before.usage.total)
        return (usage, uncertain)
    }

    private static func pinning(anchor: Sample, in anchors: [Sample]) -> [Sample] {
        var result = anchors.filter { $0.date != anchor.date }
        result.append(anchor)
        result.sort { $0.date < $1.date }

        guard let pinIndex = result.firstIndex(where: { $0.date == anchor.date }) else { return result }

        // Keep cumulative values monotonic on both sides of the pinned start anchor.
        for index in stride(from: pinIndex - 1, through: 0, by: -1) {
            let upper = result[index + 1].usage
            let current = result[index].usage
            result[index] = Sample(
                date: result[index].date,
                usage: TokenUsage(
                    input: min(current.input, upper.input),
                    output: min(current.output, upper.output),
                    requests: min(current.requests, upper.requests)
                )
            )
        }
        for index in (pinIndex + 1)..<result.count {
            let lower = result[index - 1].usage
            let current = result[index].usage
            result[index] = Sample(
                date: result[index].date,
                usage: TokenUsage(
                    input: max(current.input, lower.input),
                    output: max(current.output, lower.output),
                    requests: max(current.requests, lower.requests)
                )
            )
        }
        return result
    }

    private static func interpolate(
        at date: Date,
        in anchors: [Sample],
        metric: KeyPath<TokenUsage, Int>
    ) -> Double {
        guard let first = anchors.first, let last = anchors.last else { return 0 }
        if date <= first.date { return Double(first.usage[keyPath: metric]) }
        if date >= last.date { return Double(last.usage[keyPath: metric]) }

        for index in 0..<(anchors.count - 1) {
            let left = anchors[index]
            let right = anchors[index + 1]
            if date >= left.date && date <= right.date {
                let span = right.date.timeIntervalSince(left.date)
                guard span > 0 else { return Double(right.usage[keyPath: metric]) }
                let fraction = date.timeIntervalSince(left.date) / span
                let lo = Double(left.usage[keyPath: metric])
                let hi = Double(right.usage[keyPath: metric])
                return lo + (hi - lo) * fraction
            }
        }
        return Double(last.usage[keyPath: metric])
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
