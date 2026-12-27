import Foundation

public struct AntigravityUsageBucketDTO: Decodable, Equatable, Sendable {
    public let id: String?
    public let name: String?
    public let description: String?
    public let window: String?
    public let remainingFraction: Double?
    public let resetTime: String?

    public init(
        id: String? = nil,
        name: String? = nil,
        description: String? = nil,
        window: String? = nil,
        remainingFraction: Double? = nil,
        resetTime: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.window = window
        self.remainingFraction = remainingFraction
        self.resetTime = resetTime
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case description
        case window
        case remainingFraction = "remaining_fraction"
        case resetTime = "reset_time"
    }
}

public struct AntigravityUsageGroupDTO: Decodable, Equatable, Sendable {
    public let name: String?
    public let description: String?
    public let buckets: [AntigravityUsageBucketDTO]?

    public init(
        name: String? = nil,
        description: String? = nil,
        buckets: [AntigravityUsageBucketDTO]? = nil
    ) {
        self.name = name
        self.description = description
        self.buckets = buckets
    }
}

public struct AntigravityUsageDataDTO: Decodable, Equatable, Sendable {
    public let description: String?
    public let groups: [AntigravityUsageGroupDTO]?
    public let remainingCredits: Double?

    public init(
        description: String? = nil,
        groups: [AntigravityUsageGroupDTO]? = nil,
        remainingCredits: Double? = nil
    ) {
        self.description = description
        self.groups = groups
        self.remainingCredits = remainingCredits
    }

    private enum CodingKeys: String, CodingKey {
        case description
        case groups
        case remainingCredits = "remaining_credits"
    }
}

public struct AntigravityUsageResponseDTO: Decodable, Equatable, Sendable {
    public struct CommandDTO: Decodable, Equatable, Sendable {
        public let name: String?
        public let data: AntigravityUsageDataDTO?

        public init(name: String? = nil, data: AntigravityUsageDataDTO? = nil) {
            self.name = name
            self.data = data
        }
    }

    public let status: String?
    public let error: String?
    public let response: String?
    public let command: CommandDTO?
    public let groups: [AntigravityUsageGroupDTO]?
    public let remainingCredits: Double?

    public init(
        status: String? = nil,
        error: String? = nil,
        response: String? = nil,
        command: CommandDTO? = nil,
        groups: [AntigravityUsageGroupDTO]? = nil,
        remainingCredits: Double? = nil
    ) {
        self.status = status
        self.error = error
        self.response = response
        self.command = command
        self.groups = groups
        self.remainingCredits = remainingCredits
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard CodingKeys.allCases.contains(where: { container.contains($0) }) else {
            throw DecodingError.dataCorruptedError(
                forKey: .command,
                in: container,
                debugDescription: "The Antigravity usage response has no recognized root fields."
            )
        }

        status = try container.decodeIfPresent(String.self, forKey: .status)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        response = try container.decodeIfPresent(String.self, forKey: .response)
        command = try container.decodeIfPresent(CommandDTO.self, forKey: .command)
        groups = try container.decodeIfPresent([AntigravityUsageGroupDTO].self, forKey: .groups)
        remainingCredits = try container.decodeIfPresent(Double.self, forKey: .remainingCredits)
    }

    public var resolvedGroups: [AntigravityUsageGroupDTO] {
        command?.data?.groups ?? groups ?? []
    }

    public var resolvedRemainingCredits: Double? {
        command?.data?.remainingCredits ?? remainingCredits
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case status
        case error
        case response
        case command
        case groups
        case remainingCredits = "remaining_credits"
    }
}

public struct AntigravityCreditsResponseDTO: Decodable, Equatable, Sendable {
    public struct CommandDTO: Decodable, Equatable, Sendable {
        public struct DataDTO: Decodable, Equatable, Sendable {
            public let remainingCredits: Double?

            private enum CodingKeys: String, CodingKey {
                case remainingCredits = "remaining_credits"
            }
        }

        public let name: String?
        public let data: DataDTO?
    }

    public let status: String?
    public let error: String?
    public let command: CommandDTO?

    public var creditBalance: CreditBalance? {
        if let status, status.uppercased() != "SUCCESS" {
            return nil
        }
        guard command?.name == "credits", let amount = command?.data?.remainingCredits, amount.isFinite else {
            return nil
        }
        return CreditBalance(amount: amount)
    }
}
