import Combine
import Foundation
import UsageCore

@MainActor
final class GatewayStore: ObservableObject {
    struct Reading: Equatable {
        var count: TokenCount?
        var timeline: TokenTimeline?
        var failure: String?
        fileprivate var attemptedAt: Date?
    }

    private static let gatewaysKey = "tokenGateways"
    private static let historiesKey = "tokenHistories"

    @Published private(set) var gateways: [TokenGateway] {
        didSet {
            guard gateways != oldValue, let data = try? JSONEncoder().encode(gateways) else { return }
            defaults?.set(data, forKey: Self.gatewaysKey)
        }
    }
    @Published private var readings: [TokenGateway.ID: Reading] = [:]

    private var histories: [TokenGateway.ID: TokenHistory] {
        didSet {
            guard histories != oldValue, let data = try? JSONEncoder().encode(histories) else { return }
            defaults?.set(data, forKey: Self.historiesKey)
        }
    }

    private let counter: TokenCounter
    private let keys: any GatewayKeyStoring
    private let clock: any DateProvider
    private let defaults: UserDefaults?
    private var tasks: [TokenGateway.ID: Task<Void, Never>] = [:]

    init(
        client: any TokenUsageFetching = GatewayUsageClient(),
        keys: any GatewayKeyStoring = GatewayKeychain(),
        clock: any DateProvider = SystemDateProvider(),
        defaults: UserDefaults? = .standard
    ) {
        counter = TokenCounter(client: client)
        self.keys = keys
        self.clock = clock
        self.defaults = defaults
        gateways =
            defaults?.data(forKey: Self.gatewaysKey)
            .flatMap { try? JSONDecoder().decode([TokenGateway].self, from: $0) } ?? []
        histories =
            defaults?.data(forKey: Self.historiesKey)
            .flatMap { try? JSONDecoder().decode([TokenGateway.ID: TokenHistory].self, from: $0) } ?? [:]
    }

    func gateways(in placement: GaugePlacement) -> [TokenGateway] {
        gateways.filter { $0.placements.contains(placement) }
    }

    func reading(for gateway: TokenGateway) -> Reading {
        readings[gateway.id] ?? Reading()
    }

    func save(_ gateway: TokenGateway, apiKey: String?) throws {
        if let apiKey { try keys.save(apiKey, for: gateway.id) }

        if let index = gateways.firstIndex(where: { $0.id == gateway.id }) {
            if apiKey != nil || gateways[index].baseURL != gateway.baseURL { histories[gateway.id] = nil }
            gateways[index] = gateway
        } else {
            gateways.append(gateway)
        }
        reload(gateway)
    }

    func remove(_ gateway: TokenGateway) {
        tasks.removeValue(forKey: gateway.id)?.cancel()
        gateways.removeAll { $0.id == gateway.id }
        readings[gateway.id] = nil
        histories[gateway.id] = nil

        do {
            try keys.delete(for: gateway.id)
        } catch {
            Log.write("gateway: could not delete the API key \(error.localizedDescription)")
        }
    }

    func setShown(_ isShown: Bool, in placement: GaugePlacement, for gateway: TokenGateway) {
        guard let index = gateways.firstIndex(where: { $0.id == gateway.id }) else { return }

        if isShown {
            gateways[index].placements.insert(placement)
        } else {
            gateways[index].placements.remove(placement)
        }
    }

    func setWindow(_ window: TokenWindow, for gateway: TokenGateway) {
        guard let index = gateways.firstIndex(where: { $0.id == gateway.id }), gateways[index].window != window
        else { return }

        gateways[index].window = window
        reload(gateways[index])
    }

    func refresh(olderThan age: TimeInterval = 0) {
        for gateway in gateways where tasks[gateway.id] == nil {
            if let attemptedAt = readings[gateway.id]?.attemptedAt, clock.now.timeIntervalSince(attemptedAt) < age {
                continue
            }
            fetch(gateway)
        }
    }

    private func reload(_ gateway: TokenGateway) {
        tasks.removeValue(forKey: gateway.id)?.cancel()
        readings[gateway.id] = nil
        fetch(gateway)
    }

    private func fetch(_ gateway: TokenGateway) {
        let now = clock.now
        readings[gateway.id, default: Reading()].attemptedAt = now

        tasks[gateway.id] = Task { [weak self, counter, keys, saved = histories[gateway.id]] in
            var history = saved ?? TokenHistory()
            let result: Result<TokenTimeline, any Error>
            do {
                let apiKey = try await Self.apiKey(for: gateway, in: keys)
                result = .success(
                    try await counter.timeline(
                        gateway.window, endingAt: now, at: gateway.baseURL, apiKey: apiKey, history: &history)
                )
            } catch {
                result = .failure(error)
            }

            guard let self, !Task.isCancelled else { return }
            tasks[gateway.id] = nil
            histories[gateway.id] = history
            finish(gateway, with: result)
        }
    }

    private func finish(_ gateway: TokenGateway, with result: Result<TokenTimeline, any Error>) {
        switch result {
        case .success(let timeline):
            readings[gateway.id]?.timeline = timeline
            readings[gateway.id]?.count = timeline.total
            readings[gateway.id]?.failure = nil
            Log.write("gateway fetch: \(gateway.name) \(timeline.total.usage.total) tokens")
        case .failure(let error):
            readings[gateway.id]?.failure = Self.message(for: error)
            Log.write("gateway fetch: \(gateway.name) failed \(error.localizedDescription)")
        }
    }

    @concurrent
    private nonisolated static func apiKey(
        for gateway: TokenGateway,
        in keys: any GatewayKeyStoring
    ) async throws -> String {
        do {
            return try keys.key(for: gateway.id)
        } catch KeychainError.notFound {
            throw GatewayError.missingKey
        }
    }

    private static func message(for error: any Error) -> String {
        if let error = error as? URLError, error.isConnectivityFailure { return "Gateway unreachable" }
        return error.localizedDescription
    }
}
