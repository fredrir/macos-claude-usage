import Foundation

public struct TokenLogEvent: Equatable, Sendable {
    public let date: Date
    public let usage: TokenUsage

    public init(date: Date, usage: TokenUsage) {
        self.date = date
        self.usage = usage
    }
}

public struct TokenTimeline: Equatable, Sendable {
    public enum Granularity: Equatable, Sendable {
        case minutes(Int)
        case hours(Int)
        case days(Int)

        public var isSubDay: Bool {
            switch self {
            case .minutes, .hours: true
            case .days: false
            }
        }

        public var stepSeconds: TimeInterval {
            switch self {
            case .minutes(let minutes): TimeInterval(minutes * 60)
            case .hours(let hours): TimeInterval(hours * 3600)
            case .days(let days): TimeInterval(days * 86_400)
            }
        }
    }

    public struct Bucket: Equatable, Identifiable, Sendable {
        public let start: Date
        public let end: Date
        public let usage: TokenUsage

        public var id: Date { start }

        public init(start: Date, end: Date, usage: TokenUsage) {
            self.start = start
            self.end = end
            self.usage = usage
        }
    }

    public let window: TokenWindow
    public let start: Date
    public let end: Date
    public let granularity: Granularity
    public let buckets: [Bucket]
    public let total: TokenCount
    public let isInterpolated: Bool

    public init(
        window: TokenWindow,
        start: Date,
        end: Date,
        granularity: Granularity,
        buckets: [Bucket],
        total: TokenCount,
        isInterpolated: Bool = false
    ) {
        self.window = window
        self.start = start
        self.end = end
        self.granularity = granularity
        self.buckets = buckets
        self.total = total
        self.isInterpolated = isInterpolated
    }

    public var maxBucketTokens: Int {
        buckets.map(\.usage.total).max() ?? 0
    }

    public static func granularity(for window: TokenWindow) -> Granularity {
        let hours = window.span.duration / 3600
        switch hours {
        case ...1: return .minutes(5)
        case ...3: return .minutes(10)
        case ...6: return .minutes(15)
        case ...12: return .minutes(30)
        case ...36: return .hours(1)
        case ...48: return .hours(2)
        default:
            let days = window.span.duration / 86_400
            if days <= 45 { return .days(1) }
            if days <= 180 { return .days(7) }
            return .days(max(14, Int(ceil(days / 30))))
        }
    }

    public static func fromEvents(
        _ events: [TokenLogEvent],
        window: TokenWindow,
        endingAt now: Date,
        timeZone: TimeZone = .current
    ) -> TokenTimeline {
        let start = window.start(endingAt: now)
        let granularity = Self.granularity(for: window)
        let slots = Self.slots(from: start, to: now, granularity: granularity, timeZone: timeZone)

        var usages = Array(repeating: TokenUsage(), count: slots.count)
        for event in events {
            guard event.date >= start.addingTimeInterval(-1), event.date <= now.addingTimeInterval(1) else {
                continue
            }
            let clamped = min(max(event.date, start), now)
            let index = Self.slotIndex(for: clamped, in: slots)
            usages[index] = usages[index] + event.usage
        }

        let buckets = zip(slots, usages).map { slot, usage in
            Bucket(start: slot.start, end: slot.end, usage: usage)
        }
        let totalUsage = usages.reduce(TokenUsage(), +)
        return TokenTimeline(
            window: window,
            start: start,
            end: now,
            granularity: granularity,
            buckets: buckets,
            total: TokenCount(usage: totalUsage, isEstimate: false),
            isInterpolated: false
        )
    }

    public static func fromDailyUsage(
        _ days: [Date: TokenUsage],
        firstDayUsage: TokenUsage,
        firstDayIsEstimate: Bool,
        window: TokenWindow,
        endingAt now: Date
    ) -> TokenTimeline {
        let start = window.start(endingAt: now)
        let granularity = Self.granularity(for: window)
        let daysPerBucket: Int
        switch granularity {
        case .days(let count): daysPerBucket = max(1, count)
        case .minutes, .hours: daysPerBucket = 1
        }

        let firstDay = start.startOfUTCDay
        let lastDay = now.startOfUTCDay

        var dailyEntries: [(start: Date, end: Date, usage: TokenUsage)] = []
        var cursor = firstDay
        while cursor <= lastDay {
            let bucketStart = max(start, cursor)
            let bucketEnd = min(now, cursor.nextUTCDay)
            let usage = cursor == firstDay ? firstDayUsage : (days[cursor] ?? TokenUsage())
            dailyEntries.append((bucketStart, bucketEnd, usage))
            cursor = cursor.nextUTCDay
        }

        var buckets: [Bucket] = []
        var index = 0
        while index < dailyEntries.count {
            let sliceEnd = min(index + daysPerBucket, dailyEntries.count)
            let slice = dailyEntries[index..<sliceEnd]
            let usage = slice.reduce(TokenUsage()) { $0 + $1.usage }
            buckets.append(
                Bucket(
                    start: slice.first!.start,
                    end: slice.last!.end,
                    usage: usage
                )
            )
            index = sliceEnd
        }

        let totalUsage = buckets.reduce(TokenUsage()) { $0 + $1.usage }
        return TokenTimeline(
            window: window,
            start: start,
            end: now,
            granularity: granularity.isSubDay ? .days(1) : granularity,
            buckets: buckets,
            total: TokenCount(usage: totalUsage, isEstimate: firstDayIsEstimate),
            isInterpolated: false
        )
    }

    static func slots(
        from start: Date,
        to end: Date,
        granularity: Granularity,
        timeZone: TimeZone
    ) -> [(start: Date, end: Date)] {
        guard end > start else { return [(start, end)] }

        switch granularity {
        case .minutes, .hours:
            return subDaySlots(from: start, to: end, stepSeconds: granularity.stepSeconds, timeZone: timeZone)
        case .days(let step):
            let daysPerBucket = max(1, step)
            let firstDay = start.startOfUTCDay
            let lastDay = end.startOfUTCDay

            var daySlots: [(Date, Date)] = []
            var cursor = firstDay
            while cursor <= lastDay {
                daySlots.append((max(start, cursor), min(end, cursor.nextUTCDay)))
                cursor = cursor.nextUTCDay
            }

            var grouped: [(Date, Date)] = []
            var index = 0
            while index < daySlots.count {
                let sliceEnd = min(index + daysPerBucket, daySlots.count)
                grouped.append((daySlots[index].0, daySlots[sliceEnd - 1].1))
                index = sliceEnd
            }
            return grouped
        }
    }

    private static func subDaySlots(
        from start: Date,
        to end: Date,
        stepSeconds: TimeInterval,
        timeZone: TimeZone
    ) -> [(start: Date, end: Date)] {
        let offset = TimeInterval(timeZone.secondsFromGMT(for: start))
        let shiftedStart = start.timeIntervalSince1970 + offset
        let firstBoundaryShifted = (floor(shiftedStart / stepSeconds) + 1) * stepSeconds
        var boundary = Date(timeIntervalSince1970: firstBoundaryShifted - offset)
        if boundary <= start {
            boundary = boundary.addingTimeInterval(stepSeconds)
        }
        // Avoid an awkward sub-10% sliver bucket on the leading edge of the timeline.
        if boundary.timeIntervalSince(start) < stepSeconds * 0.1,
            boundary.addingTimeInterval(stepSeconds) <= end
        {
            boundary = boundary.addingTimeInterval(stepSeconds)
        }

        var result: [(Date, Date)] = []
        var cursor = start
        while boundary < end {
            result.append((cursor, boundary))
            cursor = boundary
            boundary = boundary.addingTimeInterval(stepSeconds)
        }
        if cursor < end || result.isEmpty {
            result.append((cursor, end))
        }
        return result
    }

    private static func slotIndex(for date: Date, in slots: [(start: Date, end: Date)]) -> Int {
        var low = 0
        var high = slots.count - 1
        while low < high {
            let mid = (low + high) / 2
            if date < slots[mid].end {
                high = mid
            } else {
                low = mid + 1
            }
        }
        return low
    }
}
