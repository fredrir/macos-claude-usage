import Foundation

public struct TokenUsage: Codable, Equatable, Sendable {
    public var input: Int
    public var output: Int
    public var requests: Int

    public init(input: Int = 0, output: Int = 0, requests: Int = 0) {
        self.input = input
        self.output = output
        self.requests = requests
    }

    public var total: Int { input + output }

    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(
            input: lhs.input + rhs.input,
            output: lhs.output + rhs.output,
            requests: lhs.requests + rhs.requests
        )
    }
}

public enum TokenWindow: Codable, Hashable, Sendable {
    case hour
    case day
    case week
    case month
    case custom(TokenSpan)

    public static let presets: [TokenWindow] = [.hour, .day, .week, .month]

    public var span: TokenSpan {
        switch self {
        case .hour: TokenSpan(1, .hours)
        case .day: TokenSpan(24, .hours)
        case .week: TokenSpan(7, .days)
        case .month: TokenSpan(30, .days)
        case .custom(let span): span
        }
    }
}

public struct TokenSpan: Codable, Hashable, Sendable {
    public enum Unit: String, Codable, CaseIterable, Sendable {
        case hours
        case days

        fileprivate var seconds: TimeInterval {
            switch self {
            case .hours: 60 * 60
            case .days: 24 * 60 * 60
            }
        }
    }

    public static let amounts = 1...999

    public let amount: Int
    public let unit: Unit

    public init(_ amount: Int, _ unit: Unit) {
        self.amount = min(max(amount, Self.amounts.lowerBound), Self.amounts.upperBound)
        self.unit = unit
    }

    public var duration: TimeInterval { Double(amount) * unit.seconds }
}
