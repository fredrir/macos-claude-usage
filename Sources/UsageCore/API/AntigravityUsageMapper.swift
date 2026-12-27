import Foundation

public struct AntigravityUsageMapper: Sendable {
    public init() {}

    public func map(
        _ response: AntigravityUsageResponseDTO,
        fetchedAt: Date,
        credits: CreditBalance? = nil
    ) -> UsageSnapshot {
        let resolvedCredits =
            credits
            ?? response.resolvedRemainingCredits.flatMap { amount in
                amount.isFinite ? CreditBalance(amount: amount) : nil
            }
        return UsageSnapshot(
            buckets: buckets(from: response),
            fetchedAt: fetchedAt,
            credits: resolvedCredits
        )
    }

    public func buckets(from response: AntigravityUsageResponseDTO) -> [UsageBucket] {
        var result: [UsageBucket] = []
        var seen = Set<String>()

        for (groupIndex, group) in response.resolvedGroups.enumerated() {
            let groupLabel = Self.groupLabel(from: group.name)
            let ordered = (group.buckets ?? [])
                .enumerated()
                .sorted { left, right in
                    let leftRank = Self.windowOrderMinutes(for: left.element.window)
                    let rightRank = Self.windowOrderMinutes(for: right.element.window)
                    if leftRank != rightRank { return leftRank < rightRank }
                    return left.offset < right.offset
                }

            for (bucketOffset, bucket) in ordered {
                guard let remaining = bucket.remainingFraction, remaining.isFinite else { continue }

                let id = Self.bucketID(
                    for: bucket,
                    groupIndex: groupIndex,
                    bucketOffset: bucketOffset
                )
                guard seen.insert(id).inserted else { continue }

                let clampedRemaining = min(1, max(0, remaining))
                let utilization = (1 - clampedRemaining) * 100
                let windowTitle = Self.windowTitle(for: bucket)
                let title = groupLabel.map { "\(windowTitle) (\($0))" } ?? windowTitle

                result.append(
                    UsageBucket(
                        id: id,
                        title: title,
                        utilization: utilization,
                        resetsAt: ISO8601DateParser.parse(bucket.resetTime),
                        severity: nil,
                        role: .other
                    )
                )
            }
        }

        return result
    }

    private static func bucketID(
        for bucket: AntigravityUsageBucketDTO,
        groupIndex: Int,
        bucketOffset: Int
    ) -> String {
        if let raw = bucket.id?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        let windowPart = bucket.window?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "bucket-\(bucketOffset)"
        return "antigravity:\(groupIndex):\(windowPart)"
    }

    private static func groupLabel(from rawName: String?) -> String? {
        guard var trimmed = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }

        let lower = trimmed.lowercased()
        if lower.hasSuffix(" models") {
            trimmed = String(trimmed.dropLast(" models".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func windowTitle(for bucket: AntigravityUsageBucketDTO) -> String {
        if let window = bucket.window?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !window.isEmpty {
            if window == "weekly" { return "Weekly limit" }
            if window == "daily" { return "Daily limit" }
            if window.hasSuffix("h"), let hours = Int(window.dropLast()), hours > 0 {
                return "\(hours)-hour limit"
            }
            if window.hasSuffix("d"), let days = Int(window.dropLast()), days > 0 {
                return days == 7 ? "Weekly limit" : "\(days)-day limit"
            }
            if window.hasSuffix("m"), let minutes = Int(window.dropLast()), minutes > 0 {
                return "\(minutes)-minute limit"
            }
        }

        if var name = bucket.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            if name.lowercased().hasSuffix(" remaining") {
                name = String(name.dropLast(" remaining".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !name.isEmpty { return name }
        }

        return "Usage limit"
    }

    private static func windowOrderMinutes(for rawWindow: String?) -> Int {
        guard let window = rawWindow?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !window.isEmpty
        else {
            return .max
        }
        if window == "daily" { return 24 * 60 }
        if window == "weekly" { return 7 * 24 * 60 }
        if window.hasSuffix("m"), let minutes = Int(window.dropLast()), minutes > 0 {
            return minutes
        }
        if window.hasSuffix("h"), let hours = Int(window.dropLast()), hours > 0 {
            return hours * 60
        }
        if window.hasSuffix("d"), let days = Int(window.dropLast()), days > 0 {
            return days * 24 * 60
        }
        return .max
    }
}
