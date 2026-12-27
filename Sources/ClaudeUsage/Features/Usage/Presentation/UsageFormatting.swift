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
