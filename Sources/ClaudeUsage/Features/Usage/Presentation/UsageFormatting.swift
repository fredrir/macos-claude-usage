import Foundation
import UsageCore

enum CreditFormatter {
    static func text(for credits: CreditBalance?) -> String {
        guard let credits else { return "Balance unavailable" }
        if credits.isUnlimited { return "Unlimited credits" }
        guard let amount = credits.amount else { return "Balance unavailable" }
        if let currency = credits.currency {
            return amount.formatted(.currency(code: currency)) + " left"
        }
        return amount.formatted(.number.precision(.fractionLength(0...2))) + " credits left"
    }
}

enum TokenFormatter {
    static func total(_ count: TokenCount) -> String {
        "\(short(count.usage.input)) input"
    }

    static func short(_ tokens: Int) -> String {
        tokens.formatted(
            .number.notation(.compactName).precision(.significantDigits(1...3)).locale(Locale(identifier: "en_US"))
        )
    }

    static func title(for window: TokenWindow) -> String {
        let span = window.span
        switch (span.unit, span.amount) {
        case (.hours, 1): return "Last hour"
        case (.hours, let hours): return "Last \(hours) hours"
        case (.days, 1): return "Last day"
        case (.days, let days): return "Last \(days) days"
        }
    }

    static func totalHeadline(_ count: TokenCount) -> String {
        let prefix = count.isEstimate ? "~" : ""
        return "\(prefix)\(short(count.usage.total))"
    }

    static func axisLabels(
        for timeline: TokenTimeline,
        timeZone: TimeZone = .current
    ) -> (leading: String, middle: String, trailing: String) {
        let midpoint = timeline.start.addingTimeInterval(timeline.end.timeIntervalSince(timeline.start) / 2)

        switch timeline.granularity {
        case .minutes:
            return (
                format(timeline.start, format: "HH:mm", timeZone: timeZone),
                format(midpoint, format: "HH:mm", timeZone: timeZone),
                "Now"
            )
        case .hours:
            let fmt = timeline.window.span.duration <= 24 * 3600 ? "HH:mm" : "EEE HH:mm"
            return (
                format(timeline.start, format: fmt, timeZone: timeZone),
                format(midpoint, format: fmt, timeZone: timeZone),
                "Now"
            )
        case .days:
            let utc = TimeZone(secondsFromGMT: 0)!
            let fmt = timeline.window.span.duration > 365 * 86_400 ? "MMM ''yy" : "MMM d"
            let firstDate = timeline.buckets.first?.start.startOfUTCDay ?? timeline.start.startOfUTCDay
            let midBucket =
                timeline.buckets.isEmpty
                ? midpoint.startOfUTCDay
                : timeline.buckets[timeline.buckets.count / 2].start.startOfUTCDay
            let lastBucketDay = timeline.buckets.last?.start.startOfUTCDay ?? timeline.end.startOfUTCDay
            let trailing =
                lastBucketDay == timeline.end.startOfUTCDay
                ? "Today"
                : format(lastBucketDay, format: fmt, timeZone: utc)
            return (
                format(firstDate, format: fmt, timeZone: utc),
                format(midBucket, format: fmt, timeZone: utc),
                trailing
            )
        }
    }

    static func bucketLabel(
        for bucket: TokenTimeline.Bucket,
        in timeline: TokenTimeline,
        timeZone: TimeZone = .current
    ) -> String {
        switch timeline.granularity {
        case .minutes:
            let startText = format(bucket.start, format: "HH:mm", timeZone: timeZone)
            let endText = format(bucket.end, format: "HH:mm", timeZone: timeZone)
            return startText == endText ? startText : "\(startText)–\(endText)"

        case .hours:
            let startText = format(bucket.start, format: "HH:mm", timeZone: timeZone)
            let endText = format(bucket.end, format: "HH:mm", timeZone: timeZone)
            let dayText = format(bucket.start, format: "EEE", timeZone: timeZone)
            return "\(dayText) \(startText)–\(endText)"

        case .days(let step):
            let utc = TimeZone(secondsFromGMT: 0)!
            let firstDay = bucket.start.startOfUTCDay
            if step <= 1 {
                if firstDay == timeline.end.startOfUTCDay {
                    return "Today, \(format(firstDay, format: "MMM d", timeZone: utc))"
                }
                return format(firstDay, format: "EEE, MMM d", timeZone: utc)
            }

            let lastDay = max(firstDay, bucket.end.addingTimeInterval(-1).startOfUTCDay)
            if firstDay == lastDay {
                return format(firstDay, format: "MMM d", timeZone: utc)
            }
            let startMonth = format(firstDay, format: "MMM", timeZone: utc)
            let endMonth = format(lastDay, format: "MMM", timeZone: utc)
            if startMonth == endMonth {
                return "\(format(firstDay, format: "MMM d", timeZone: utc))–\(format(lastDay, format: "d", timeZone: utc))"
            }
            return "\(format(firstDay, format: "MMM d", timeZone: utc)) – \(format(lastDay, format: "MMM d", timeZone: utc))"
        }
    }

    private static func format(_ date: Date, format: String, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}

enum ResetFormatter {
    static func text(for date: Date?, relativeTo now: Date) -> String? {
        guard let date else { return nil }
        let interval = date.timeIntervalSince(now)
        guard interval > 0 else { return "Resets now" }

        if interval < 24 * 3600 {
            let hours = Int(interval) / 3600
            let minutes = (Int(interval) % 3600) / 60
            return hours > 0 ? "Resets in \(hours)h \(minutes)m" : "Resets in \(minutes)m"
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE HH:mm"
        return "Resets \(formatter.string(from: date))"
    }
}
