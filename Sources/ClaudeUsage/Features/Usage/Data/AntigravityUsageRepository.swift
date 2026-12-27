import Foundation
import UsageCore

actor AntigravityUsageRepository {
    private struct CachedPayload: Codable, Sendable {
        let fetchedAt: Date
        let raw: Data
        let credits: CreditBalance?
    }

    private let client: any AntigravityUsageFetching
    private let cacheURL: URL
    private let pollingStateURL: URL
    private let policy: PollingPolicy
    private let clock: any DateProvider
    private let mapper: AntigravityUsageMapper

    private var pollingState = PollingState()
    private var hasLoadedPollingState = false

    init(
        client: any AntigravityUsageFetching = AntigravityUsageClient(),
        cacheURL: URL = AppPaths.antigravityCachedPayload,
        pollingStateURL: URL = AppPaths.antigravityPollingState,
        policy: PollingPolicy = PollingPolicy(authenticationDelay: 15 * 60),
        clock: any DateProvider = SystemDateProvider(),
        mapper: AntigravityUsageMapper = AntigravityUsageMapper()
    ) {
        self.client = client
        self.cacheURL = cacheURL
        self.pollingStateURL = pollingStateURL
        self.policy = policy
        self.clock = clock
        self.mapper = mapper
    }

    func loadCachedSnapshot() -> UsageSnapshot? {
        loadPollingStateIfNeeded()

        guard
            let data = try? Data(contentsOf: cacheURL),
            let payload = try? JSONDecoder().decode(CachedPayload.self, from: data),
            let response = try? AntigravityUsageClient.decode(payload.raw)
        else {
            return nil
        }

        if pollingState.lastAttemptAt == nil, pollingState.nextAllowedAttemptAt == nil {
            pollingState.lastSuccessAt = payload.fetchedAt
            pollingState.nextAllowedAttemptAt = payload.fetchedAt.addingTimeInterval(
                policy.minimumSpacing
            )
            pollingState.restriction = .minimumSpacing
            persistPollingStateBestEffort(context: "Antigravity cache migration")
        }

        return mapper.map(response, fetchedAt: payload.fetchedAt, credits: payload.credits)
    }

    /// Drops everything the signed-out account left behind so no stale usage survives a sign-out.
    func clearCachedUsage() {
        pollingState = PollingState()
        hasLoadedPollingState = true
        try? FileManager.default.removeItem(at: cacheURL)
        try? FileManager.default.removeItem(at: pollingStateURL)
    }

    /// Clears the backoff a signed-out account accumulated so a fresh sign-in fetches straight away.
    func allowImmediateRefresh() {
        pollingState = PollingState()
        hasLoadedPollingState = true
        persistPollingStateBestEffort(context: "Antigravity sign-in")
    }

    func refresh(force: Bool = false) async -> UsageRefreshOutcome {
        loadPollingStateIfNeeded()

        let startedAt = clock.now
        switch policy.decision(for: pollingState, at: startedAt) {
        case .allowed:
            break
        case .deferred(let until, let restriction):
            // A manual refresh skips our own spacing and error backoff, never server penalties or auth waits.
            guard force, restriction == .minimumSpacing || restriction == .errorBackoff else {
                return .deferred(until: until, restriction: restriction)
            }
        }

        pollingState = policy.recordingAttempt(in: pollingState, at: startedAt)
        do {
            try persistPollingState()
        } catch {
            let message = "Could not save Antigravity request scheduling state: \(error.localizedDescription)"
            Log.write("antigravity fetch: refused before request \(message)")
            return .failed(message)
        }

        do {
            let result = try await client.fetch()
            let finishedAt = clock.now
            let snapshot = mapper.map(result.response, fetchedAt: finishedAt, credits: result.credits)

            pollingState = policy.recordingSuccess(in: pollingState, at: finishedAt)
            persistPollingStateBestEffort(context: "successful Antigravity response")
            persistCacheBestEffort(raw: result.raw, fetchedAt: finishedAt, credits: result.credits)
            return .updated(snapshot)
        } catch let error as AntigravityUsageError {
            switch error {
            case .authenticationRequired:
                return recordAuthenticationFailure(error.localizedDescription)
            case .offline(let message):
                return .offline(message)
            case .executableNotFound, .timedOut, .commandFailed, .undecodable:
                return recordFailure(error.localizedDescription)
            }
        } catch let error as URLError where error.isConnectivityFailure {
            return .offline(error.localizedDescription)
        } catch is CancellationError {
            return .failed("Antigravity refresh cancelled.")
        } catch {
            return recordFailure(error.localizedDescription)
        }
    }

    private func recordAuthenticationFailure(_ message: String) -> UsageRefreshOutcome {
        pollingState = policy.recordingAuthenticationFailure(in: pollingState, at: clock.now)
        persistPollingStateBestEffort(context: "Antigravity authentication failure")
        return .authenticationFailed(message)
    }

    private func recordFailure(_ message: String) -> UsageRefreshOutcome {
        pollingState = policy.recordingFailure(in: pollingState, at: clock.now)
        persistPollingStateBestEffort(context: "failed Antigravity response")
        return .failed(message)
    }

    private func loadPollingStateIfNeeded() {
        guard !hasLoadedPollingState else { return }
        defer { hasLoadedPollingState = true }

        guard let data = try? Data(contentsOf: pollingStateURL) else { return }
        do {
            pollingState = try JSONDecoder().decode(PollingState.self, from: data)
        } catch {
            Log.write("Antigravity polling state: ignored unreadable file \(error.localizedDescription)")
        }
    }

    private func persistPollingState() throws {
        let encoded = try JSONEncoder().encode(pollingState)
        try encoded.write(to: pollingStateURL, options: .atomic)
    }

    private func persistPollingStateBestEffort(context: String) {
        do {
            try persistPollingState()
        } catch {
            Log.write("Antigravity polling state: save failed after \(context) \(error.localizedDescription)")
        }
    }

    private func persistCacheBestEffort(raw: Data, fetchedAt: Date, credits: CreditBalance?) {
        do {
            let payload = CachedPayload(fetchedAt: fetchedAt, raw: raw, credits: credits)
            let encoded = try JSONEncoder().encode(payload)
            try encoded.write(to: cacheURL, options: .atomic)
        } catch {
            Log.write("Antigravity cache: save failed \(error.localizedDescription)")
        }
    }
}
