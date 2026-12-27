import Combine
import Foundation
import UsageCore

@MainActor
final class UsageStore: ObservableObject {
    enum Status: Equatable {
        case loading
        case signedOut
        case ok
        case throttled(until: Date)
        case rateLimited(until: Date)
        case authExpired(String)
        case offline
        case failed(String)
    }

    struct AuthFeedback: Equatable {
        enum Kind: Equatable {
            case info
            case failure
        }

        let kind: Kind
        let message: String

        var failure: String? { kind == .failure ? message : nil }
    }

    private static let gaugeLayoutKey = "gaugeLayout"
    private static let creditDisplayKey = "creditDisplaySettings"
    static let stalenessThreshold: TimeInterval = 60 * 60

    @Published private(set) var buckets: [UsageBucket] = []
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var status: Status = .loading
    @Published private(set) var codexBuckets: [UsageBucket] = []
    @Published private(set) var codexLastUpdated: Date?
    @Published private(set) var codexStatus: Status = .loading
    @Published private(set) var antigravityBuckets: [UsageBucket] = []
    @Published private(set) var antigravityLastUpdated: Date?
    @Published private(set) var antigravityStatus: Status = .loading
    @Published private(set) var claudeCredits: CreditBalance?
    @Published private(set) var codexCredits: CreditBalance?
    @Published private(set) var antigravityCredits: CreditBalance?
    @Published var pollInterval: TimeInterval {
        didSet { defaults?.set(pollInterval, forKey: "pollInterval") }
    }
    @Published private(set) var claudeIsSignedIn: Bool = false
    @Published private(set) var codexIsSignedIn: Bool = false
    @Published private(set) var antigravityIsSignedIn: Bool = false
    @Published private(set) var claudeEmail: String?
    @Published private(set) var codexEmail: String?
    @Published private(set) var antigravityEmail: String?
    @Published private(set) var isSigningInClaude: Bool = false
    @Published private(set) var isSigningInCodex: Bool = false
    @Published private(set) var isSigningInAntigravity: Bool = false
    @Published private(set) var isSigningOutClaude: Bool = false
    @Published private(set) var isSigningOutCodex: Bool = false
    @Published private(set) var isSigningOutAntigravity: Bool = false
    @Published private(set) var claudeAuthFeedback: AuthFeedback?
    @Published private(set) var codexAuthFeedback: AuthFeedback?
    @Published private(set) var antigravityAuthFeedback: AuthFeedback?
    @Published private(set) var isRefreshing: Bool = false
    @Published private(set) var showsRefreshSpinner: Bool = false
    @Published private(set) var gaugeLayout: GaugeLayout {
        didSet {
            guard gaugeLayout != oldValue, let data = try? JSONEncoder().encode(gaugeLayout) else { return }
            defaults?.set(data, forKey: Self.gaugeLayoutKey)
        }
    }
    @Published private(set) var creditDisplaySettings: CreditDisplaySettings {
        didSet {
            guard creditDisplaySettings != oldValue, let data = try? JSONEncoder().encode(creditDisplaySettings) else {
                return
            }
            defaults?.set(data, forKey: Self.creditDisplayKey)
        }
    }

    let gatewayStore: GatewayStore

    private let defaults: UserDefaults?
    private let repository: UsageRepository?
    private let codexRepository: CodexUsageRepository?
    private let antigravityRepository: AntigravityUsageRepository?
    private let claudeAuth: any ProviderAuthenticating
    private let codexAuth: any ProviderAuthenticating
    private let antigravityAuth: any ProviderAuthenticating
    private let clock: any DateProvider
    private let network: NetworkMonitor?
    private var refreshTask: Task<Void, Never>?
    private var timer: Timer?

    var now: Date { clock.now }

    var isStale: Bool {
        guard let lastUpdated else { return true }
        return now.timeIntervalSince(lastUpdated) > Self.stalenessThreshold
    }

    init(
        repository: UsageRepository = UsageRepository(),
        codexRepository: CodexUsageRepository = CodexUsageRepository(),
        antigravityRepository: AntigravityUsageRepository = AntigravityUsageRepository(),
        claudeAuth: any ProviderAuthenticating = ClaudeAuthentication(),
        codexAuth: any ProviderAuthenticating = CodexAuthentication(),
        antigravityAuth: any ProviderAuthenticating = AntigravityAuthentication(),
        clock: any DateProvider = SystemDateProvider(),
        network: NetworkMonitor? = NetworkMonitor(),
        defaults: UserDefaults = .standard,
        gatewayStore: GatewayStore? = nil
    ) {
        self.gatewayStore = gatewayStore ?? GatewayStore(clock: clock, defaults: defaults)
        self.defaults = defaults
        self.repository = repository
        self.codexRepository = codexRepository
        self.antigravityRepository = antigravityRepository
        self.claudeAuth = claudeAuth
        self.codexAuth = codexAuth
        self.antigravityAuth = antigravityAuth
        self.clock = clock
        self.network = network
        let stored = defaults.double(forKey: "pollInterval")
        pollInterval = stored > 0 ? stored : 30 * 60
        gaugeLayout =
            defaults.data(forKey: Self.gaugeLayoutKey)
            .flatMap { try? JSONDecoder().decode(GaugeLayout.self, from: $0) } ?? GaugeLayout()
        creditDisplaySettings =
            defaults.data(forKey: Self.creditDisplayKey)
            .flatMap { try? JSONDecoder().decode(CreditDisplaySettings.self, from: $0) } ?? CreditDisplaySettings()
    }

    init(
        fixture buckets: [UsageBucket],
        codexBuckets: [UsageBucket] = [],
        antigravityBuckets: [UsageBucket] = [],
        claudeCredits: CreditBalance? = nil,
        codexCredits: CreditBalance? = nil,
        antigravityCredits: CreditBalance? = nil,
        lastUpdated: Date,
        codexLastUpdated: Date? = nil,
        antigravityLastUpdated: Date? = nil,
        status: Status = .ok,
        codexStatus: Status = .ok,
        antigravityStatus: Status = .ok,
        pollInterval: TimeInterval = 30 * 60,
        claudeAuth: any ProviderAuthenticating = FixedAuthentication(signedIn: true),
        codexAuth: any ProviderAuthenticating = FixedAuthentication(signedIn: true),
        antigravityAuth: any ProviderAuthenticating = FixedAuthentication(signedIn: true),
        clock: any DateProvider,
        gatewayStore: GatewayStore? = nil
    ) {
        self.gatewayStore = gatewayStore ?? GatewayStore(clock: clock, defaults: nil)
        defaults = nil
        creditDisplaySettings = CreditDisplaySettings()
        self.claudeCredits = claudeCredits
        self.codexCredits = codexCredits
        self.antigravityCredits = antigravityCredits
        repository = nil
        codexRepository = nil
        antigravityRepository = nil
        network = nil
        self.claudeAuth = claudeAuth
        self.codexAuth = codexAuth
        self.antigravityAuth = antigravityAuth
        self.clock = clock
        self.pollInterval = pollInterval
        self.buckets = buckets
        self.lastUpdated = lastUpdated
        self.status = status
        self.codexBuckets = codexBuckets
        self.codexLastUpdated = codexLastUpdated ?? (codexBuckets.isEmpty && codexCredits == nil ? nil : lastUpdated)
        self.codexStatus = codexStatus
        self.antigravityBuckets = antigravityBuckets
        self.antigravityLastUpdated =
            antigravityLastUpdated ?? (antigravityBuckets.isEmpty && antigravityCredits == nil ? nil : lastUpdated)
        self.antigravityStatus = antigravityStatus
        var gaugeLayout = GaugeLayout()
        gaugeLayout.discover(buckets, from: .claude)
        gaugeLayout.discover(codexBuckets, from: .codex)
        gaugeLayout.discover(antigravityBuckets, from: .antigravity)
        self.gaugeLayout = gaugeLayout
    }

    func start() {
        guard timer == nil, repository != nil || codexRepository != nil || antigravityRepository != nil else { return }

        network?.onReconnect = { [weak self] in
            self?.gatewayStore.refresh()
            self?.refreshAfterReconnect()
        }
        network?.start()
        gatewayStore.refresh()

        isRefreshing = true
        showsRefreshSpinner = true
        refreshTask = Task { [weak self] in
            guard let self else { return }
            await loadCachedSnapshots()
            await performRefresh(manual: false)
            refreshTask = nil
            isRefreshing = false
            showsRefreshSpinner = false
        }

        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer?.tolerance = 10
    }

    func refreshSilently() {
        gatewayStore.refresh()
        scheduleRefresh(manual: true, showsProgress: false)
    }

    func refreshManually() {
        gatewayStore.refresh()
        scheduleRefresh(manual: true)
    }

    private func refreshAfterReconnect() {
        guard status == .offline || codexStatus == .offline || antigravityStatus == .offline else { return }
        Log.write("network: reconnected, refreshing")
        scheduleRefresh(manual: true)
    }

    func refreshAuthState() async {
        async let claudeSignedIn = claudeAuth.isSignedIn()
        async let codexSignedIn = codexAuth.isSignedIn()
        async let antigravitySignedIn = antigravityAuth.isSignedIn()
        let (isClaudeSignedIn, isCodexSignedIn, isAntigravitySignedIn) = await (
            claudeSignedIn,
            codexSignedIn,
            antigravitySignedIn
        )

        async let resolvedClaudeEmail = claudeAuth.accountLabel()
        async let resolvedCodexEmail = codexAuth.accountLabel()
        async let resolvedAntigravityEmail = antigravityAuth.accountLabel()
        let (claudeLabel, codexLabel, antigravityLabel) = await (
            resolvedClaudeEmail,
            resolvedCodexEmail,
            resolvedAntigravityEmail
        )

        claudeEmail = claudeLabel
        codexEmail = codexLabel
        antigravityEmail = antigravityLabel
        claudeIsSignedIn = isClaudeSignedIn
        codexIsSignedIn = isCodexSignedIn
        antigravityIsSignedIn = isAntigravitySignedIn

        if !isClaudeSignedIn { clearClaude() }
        if !isCodexSignedIn { clearCodex() }
        if !isAntigravitySignedIn { clearAntigravity() }
    }

    func signInClaude() {
        guard !isSigningInClaude else { return }
        isSigningInClaude = true
        claudeAuthFeedback = nil

        Task {
            defer { isSigningInClaude = false }
            do {
                try await claudeAuth.signIn()
                await repository?.allowImmediateRefresh()
                await refreshAuthState()
                Log.write("claude sign-in: succeeded")
                refreshManually()
            } catch {
                claudeAuthFeedback = Self.signInFeedback(for: error)
                Log.write("claude sign-in: failed \(error.localizedDescription)")
            }
        }
    }

    func signOutClaude() {
        guard !isSigningOutClaude else { return }
        isSigningOutClaude = true
        claudeAuthFeedback = nil

        Task {
            defer { isSigningOutClaude = false }
            do {
                try await claudeAuth.signOut()
                await repository?.clearCachedUsage()
                await refreshAuthState()
                claudeAuthFeedback = AuthFeedback(kind: .info, message: "Signed out.")
                Log.write("claude sign-out: succeeded")
            } catch {
                claudeAuthFeedback = Self.signOutFeedback(for: error)
                Log.write("claude sign-out: failed \(error.localizedDescription)")
            }
        }
    }

    func cancelClaudeSignIn() {
        guard isSigningInClaude else { return }
        Task { await claudeAuth.cancelSignIn() }
    }

    func signInCodex() {
        guard !isSigningInCodex else { return }
        isSigningInCodex = true
        codexAuthFeedback = nil

        Task {
            defer { isSigningInCodex = false }
            do {
                try await codexAuth.signIn()
                await codexRepository?.allowImmediateRefresh()
                await refreshAuthState()
                Log.write("codex sign-in: succeeded")
                refreshManually()
            } catch {
                codexAuthFeedback = Self.signInFeedback(for: error)
                Log.write("codex sign-in: failed \(error.localizedDescription)")
            }
        }
    }

    func signOutCodex() {
        guard !isSigningOutCodex else { return }
        isSigningOutCodex = true
        codexAuthFeedback = nil

        Task {
            defer { isSigningOutCodex = false }
            do {
                try await codexAuth.signOut()
                await codexRepository?.clearCachedUsage()
                await refreshAuthState()
                codexAuthFeedback = AuthFeedback(kind: .info, message: "Signed out.")
                Log.write("codex sign-out: succeeded")
            } catch {
                codexAuthFeedback = Self.signOutFeedback(for: error)
                Log.write("codex sign-out: failed \(error.localizedDescription)")
            }
        }
    }

    func cancelCodexSignIn() {
        guard isSigningInCodex else { return }
        Task { await codexAuth.cancelSignIn() }
    }

    func signInAntigravity() {
        guard !isSigningInAntigravity else { return }
        isSigningInAntigravity = true
        antigravityAuthFeedback = nil

        Task {
            defer { isSigningInAntigravity = false }
            do {
                try await antigravityAuth.signIn()
                await antigravityRepository?.allowImmediateRefresh()
                await refreshAuthState()
                Log.write("antigravity sign-in: succeeded")
                refreshManually()
            } catch {
                antigravityAuthFeedback = Self.signInFeedback(for: error)
                Log.write("antigravity sign-in: failed \(error.localizedDescription)")
            }
        }
    }

    func signOutAntigravity() {
        guard !isSigningOutAntigravity else { return }
        isSigningOutAntigravity = true
        antigravityAuthFeedback = nil

        Task {
            defer { isSigningOutAntigravity = false }
            do {
                try await antigravityAuth.signOut()
                await antigravityRepository?.clearCachedUsage()
                await refreshAuthState()
                antigravityAuthFeedback = AuthFeedback(kind: .info, message: "Signed out.")
                Log.write("antigravity sign-out: succeeded")
            } catch {
                antigravityAuthFeedback = Self.signOutFeedback(for: error)
                Log.write("antigravity sign-out: failed \(error.localizedDescription)")
            }
        }
    }

    func cancelAntigravitySignIn() {
        guard isSigningInAntigravity else { return }
        Task { await antigravityAuth.cancelSignIn() }
    }

    func setGauge(_ id: GaugeEntry.ID, shown: Bool, in placement: GaugePlacement) {
        gaugeLayout.setShown(shown, in: placement, for: id)
    }

    func setCredits(_ provider: UsageProvider, shown: Bool, in placement: GaugePlacement) {
        if shown {
            creditDisplaySettings[provider].placements.insert(placement)
        } else {
            creditDisplaySettings[provider].placements.remove(placement)
        }
    }

    func setCreditGaugeAmount(_ amount: Double?, for provider: UsageProvider) {
        let preference = creditDisplaySettings[provider]
        let sanitized = CreditDisplayPreference.sanitized(amount)
        guard sanitized != preference.fullGaugeAmount,
            sanitized != preference.resolvedFullGaugeAmount(for: credits(for: provider))
        else { return }

        creditDisplaySettings[provider].fullGaugeAmount = sanitized
    }

    func moveGauges(fromOffsets source: IndexSet, toOffset destination: Int) {
        gaugeLayout.move(fromOffsets: source, toOffset: destination)
    }

    private static func signInFeedback(for error: Error) -> AuthFeedback {
        if error is CancellationError { return AuthFeedback(kind: .info, message: "Sign-in cancelled.") }
        if case .cancelled? = error as? OAuthServerError {
            return AuthFeedback(kind: .info, message: "Sign-in cancelled.")
        }
        return AuthFeedback(kind: .failure, message: "Sign-in failed: \(error.localizedDescription)")
    }

    private static func signOutFeedback(for error: Error) -> AuthFeedback {
        AuthFeedback(kind: .failure, message: "Sign-out failed: \(error.localizedDescription)")
    }

    private func clearClaude() {
        buckets = []
        claudeCredits = nil
        lastUpdated = nil
        claudeEmail = nil
        if status != .signedOut { status = .signedOut }
    }

    private func clearCodex() {
        codexBuckets = []
        codexCredits = nil
        codexLastUpdated = nil
        codexEmail = nil
        if codexStatus != .signedOut { codexStatus = .signedOut }
    }

    private func clearAntigravity() {
        antigravityBuckets = []
        antigravityCredits = nil
        antigravityLastUpdated = nil
        antigravityEmail = nil
        if antigravityStatus != .signedOut { antigravityStatus = .signedOut }
    }

    private func tick() {
        objectWillChange.send()
        gatewayStore.refresh(olderThan: pollInterval)

        if claudeNeedsRefresh(threshold: pollInterval)
            || codexNeedsRefresh(threshold: pollInterval)
            || antigravityNeedsRefresh(threshold: pollInterval)
        {
            scheduleRefresh(manual: false)
        }
    }

    private func scheduleRefresh(manual: Bool, showsProgress: Bool = true) {
        guard repository != nil || codexRepository != nil || antigravityRepository != nil else { return }
        guard refreshTask == nil else {
            if showsProgress { showsRefreshSpinner = true }
            return
        }

        isRefreshing = true
        if showsProgress { showsRefreshSpinner = true }
        refreshTask = Task { [weak self] in
            guard let self else { return }
            await performRefresh(manual: manual)
            refreshTask = nil
            isRefreshing = false
            showsRefreshSpinner = false
        }
    }

    private func loadCachedSnapshots() async {
        await refreshAuthState()
        async let claudeSnapshot = repository?.loadCachedSnapshot()
        async let codexSnapshot = codexRepository?.loadCachedSnapshot()
        async let antigravitySnapshot = antigravityRepository?.loadCachedSnapshot()

        let (cachedClaude, cachedCodex, cachedAntigravity) = await (
            claudeSnapshot,
            codexSnapshot,
            antigravitySnapshot
        )
        if claudeIsSignedIn, let cachedClaude { apply(cachedClaude) }
        if codexIsSignedIn, let cachedCodex { applyCodex(cachedCodex) }
        if antigravityIsSignedIn, let cachedAntigravity { applyAntigravity(cachedAntigravity) }
    }

    func performRefresh(manual: Bool) async {
        enum ProviderResult: Sendable {
            case claude(UsageRefreshOutcome)
            case codex(UsageRefreshOutcome)
            case antigravity(UsageRefreshOutcome)
        }

        await refreshAuthState()

        if let network, !network.isOnline {
            if claudeIsSignedIn { status = .offline }
            if codexIsSignedIn { codexStatus = .offline }
            if antigravityIsSignedIn { antigravityStatus = .offline }
            Log.write("fetch: skipped, offline")
            return
        }

        let reason = manual ? "manual" : "scheduled"
        await withTaskGroup(of: ProviderResult.self) { group in
            if let repository, claudeIsSignedIn {
                Log.write("fetch: requesting (\(reason))")
                group.addTask { .claude(await repository.refresh(force: manual)) }
            }
            if let codexRepository, codexIsSignedIn {
                Log.write("codex fetch: requesting (\(reason))")
                group.addTask { .codex(await codexRepository.refresh(force: manual)) }
            }
            if let antigravityRepository, antigravityIsSignedIn {
                Log.write("antigravity fetch: requesting (\(reason))")
                group.addTask { .antigravity(await antigravityRepository.refresh(force: manual)) }
            }

            for await result in group {
                switch result {
                case .claude(let outcome):
                    applyClaude(outcome)
                case .codex(let outcome):
                    applyCodex(outcome)
                case .antigravity(let outcome):
                    applyAntigravity(outcome)
                }
            }
        }
    }

    private func applyClaude(_ outcome: UsageRefreshOutcome) {
        switch outcome {
        case .updated(let snapshot):
            apply(snapshot)
            status = .ok
            Log.write(
                "fetch: 200, \(buckets.count) window(s)"
                    + buckets.map {
                        "\($0.title) \(Int($0.remaining.rounded()))% left"
                    }.joined(separator: ", ")
            )

        case .deferred(let until, let restriction):
            switch restriction {
            case .serverRateLimit:
                status = .rateLimited(until: until)
            case .authentication:
                if case .authExpired = status {
                } else {
                    status = .authExpired("Sign-in unavailable retrying shortly.")
                }
            case .errorBackoff:
                if case .failed = status {
                } else {
                    status = .failed("Temporary error waiting before retrying.")
                }
            case .minimumSpacing:
                if status != .offline { status = .throttled(until: until) }
            }
            Log.write("fetch: deferred until \(Self.clockText(until)) (\(restriction.rawValue))")

        case .authenticationFailed(let message):
            status = .authExpired(message)
            Log.write("fetch: authentication failed \(message)")

        case .offline(let message):
            status = .offline
            Log.write("fetch: offline \(message)")

        case .failed(let message):
            status = .failed(message)
            Log.write("fetch: failed \(message)")
        }
    }

    private func applyCodex(_ outcome: UsageRefreshOutcome) {
        switch outcome {
        case .updated(let snapshot):
            applyCodex(snapshot)
            codexStatus = .ok
            Log.write(
                "codex fetch: success, \(codexBuckets.count) window(s)"
                    + codexBuckets.map {
                        "\($0.title) \(Int($0.remaining.rounded()))% left"
                    }.joined(separator: ", ")
            )

        case .deferred(let until, let restriction):
            switch restriction {
            case .serverRateLimit:
                codexStatus = .rateLimited(until: until)
            case .authentication:
                if case .authExpired = codexStatus {
                } else {
                    codexStatus = .authExpired("Codex sign-in unavailable retrying later.")
                }
            case .errorBackoff:
                if case .failed = codexStatus {
                } else {
                    codexStatus = .failed("Codex temporarily unavailable waiting before retrying.")
                }
            case .minimumSpacing:
                if codexStatus != .offline { codexStatus = .throttled(until: until) }
            }
            Log.write("codex fetch: deferred until \(Self.clockText(until)) (\(restriction.rawValue))")

        case .authenticationFailed(let message):
            codexStatus = .authExpired(message)
            Log.write("codex fetch: authentication failed \(message)")

        case .offline(let message):
            codexStatus = .offline
            Log.write("codex fetch: offline \(message)")

        case .failed(let message):
            codexStatus = .failed(message)
            Log.write("codex fetch: failed \(message)")
        }
    }

    private func apply(_ snapshot: UsageSnapshot) {
        buckets = snapshot.buckets
        claudeCredits = snapshot.credits
        lastUpdated = snapshot.fetchedAt
        gaugeLayout.discover(snapshot.buckets, from: .claude)
    }

    private func applyCodex(_ snapshot: UsageSnapshot) {
        codexBuckets = snapshot.buckets
        codexCredits = snapshot.credits
        codexLastUpdated = snapshot.fetchedAt
        gaugeLayout.discover(snapshot.buckets, from: .codex)
    }

    private func applyAntigravity(_ outcome: UsageRefreshOutcome) {
        switch outcome {
        case .updated(let snapshot):
            applyAntigravity(snapshot)
            antigravityStatus = .ok
            Log.write(
                "antigravity fetch: success, \(antigravityBuckets.count) window(s)"
                    + antigravityBuckets.map {
                        "\($0.title) \(Int($0.remaining.rounded()))% left"
                    }.joined(separator: ", ")
            )

        case .deferred(let until, let restriction):
            switch restriction {
            case .serverRateLimit:
                antigravityStatus = .rateLimited(until: until)
            case .authentication:
                if case .authExpired = antigravityStatus {
                } else {
                    antigravityStatus = .authExpired("Antigravity sign-in unavailable retrying later.")
                }
            case .errorBackoff:
                if case .failed = antigravityStatus {
                } else {
                    antigravityStatus = .failed("Antigravity temporarily unavailable waiting before retrying.")
                }
            case .minimumSpacing:
                if antigravityStatus != .offline { antigravityStatus = .throttled(until: until) }
            }
            Log.write("antigravity fetch: deferred until \(Self.clockText(until)) (\(restriction.rawValue))")

        case .authenticationFailed(let message):
            antigravityStatus = .authExpired(message)
            Log.write("antigravity fetch: authentication failed \(message)")

        case .offline(let message):
            antigravityStatus = .offline
            Log.write("antigravity fetch: offline \(message)")

        case .failed(let message):
            antigravityStatus = .failed(message)
            Log.write("antigravity fetch: failed \(message)")
        }
    }

    private func applyAntigravity(_ snapshot: UsageSnapshot) {
        antigravityBuckets = snapshot.buckets
        antigravityCredits = snapshot.credits
        antigravityLastUpdated = snapshot.fetchedAt
        gaugeLayout.discover(snapshot.buckets, from: .antigravity)
    }

    private func claudeNeedsRefresh(threshold: TimeInterval) -> Bool {
        claudeIsSignedIn && needsRefresh(lastUpdated: lastUpdated, threshold: threshold)
    }

    private func codexNeedsRefresh(threshold: TimeInterval) -> Bool {
        codexIsSignedIn && needsRefresh(lastUpdated: codexLastUpdated, threshold: threshold)
    }

    private func antigravityNeedsRefresh(threshold: TimeInterval) -> Bool {
        antigravityIsSignedIn && needsRefresh(lastUpdated: antigravityLastUpdated, threshold: threshold)
    }

    private func needsRefresh(lastUpdated: Date?, threshold: TimeInterval) -> Bool {
        guard let lastUpdated else { return true }
        return now.timeIntervalSince(lastUpdated) >= threshold
    }

    private static func clockText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}

extension UsageStore {
    func credits(for provider: UsageProvider) -> CreditBalance? {
        switch provider {
        case .claude: claudeCredits
        case .codex: codexCredits
        case .antigravity: antigravityCredits
        }
    }

    func creditProviders(in placement: GaugePlacement) -> [UsageProvider] {
        UsageProvider.allCases.filter { creditDisplaySettings[$0].placements.contains(placement) }
    }

    func creditFraction(for provider: UsageProvider) -> Double? {
        let credits = credits(for: provider)
        return credits?.remainingFraction(
            fullAmount: creditDisplaySettings[provider].resolvedFullGaugeAmount(for: credits)
        )
    }

    func buckets(from provider: UsageProvider) -> [UsageBucket] {
        switch provider {
        case .claude: buckets
        case .codex: codexBuckets
        case .antigravity: antigravityBuckets
        }
    }

    func isStale(for provider: UsageProvider) -> Bool {
        switch provider {
        case .claude: isStale
        case .codex: codexIsStale
        case .antigravity: antigravityIsStale
        }
    }

    func isSignedIn(for provider: UsageProvider) -> Bool {
        switch provider {
        case .claude: claudeIsSignedIn
        case .codex: codexIsSignedIn
        case .antigravity: antigravityIsSignedIn
        }
    }

    func bucket(for entry: GaugeEntry) -> UsageBucket? {
        buckets(from: entry.provider).first { $0.id == entry.bucketID }
    }

    func buckets(from provider: UsageProvider, in placement: GaugePlacement) -> [UsageBucket] {
        let available = buckets(from: provider)
        return gaugeLayout.bucketIDs(from: provider, in: placement).compactMap { id in
            available.first { $0.id == id }
        }
    }

    var statusMessage: String? {
        statusMessage(for: status, lastUpdated: lastUpdated)
    }

    var codexStatusMessage: String? {
        statusMessage(for: codexStatus, lastUpdated: codexLastUpdated)
    }

    var codexIsStale: Bool {
        isStale(lastUpdated: codexLastUpdated)
    }

    var codexStatusIcon: String {
        statusIcon(for: codexStatus, isStale: codexIsStale)
    }

    var codexStatusIsWarning: Bool {
        statusIsWarning(for: codexStatus, isStale: codexIsStale)
    }

    var antigravityStatusMessage: String? {
        statusMessage(for: antigravityStatus, lastUpdated: antigravityLastUpdated)
    }

    var antigravityIsStale: Bool {
        isStale(lastUpdated: antigravityLastUpdated)
    }

    var antigravityStatusIcon: String {
        statusIcon(for: antigravityStatus, isStale: antigravityIsStale)
    }

    var antigravityStatusIsWarning: Bool {
        statusIsWarning(for: antigravityStatus, isStale: antigravityIsStale)
    }

    private func statusMessage(for status: Status, lastUpdated: Date?) -> String? {
        switch status {
        case .loading:
            return lastUpdated == nil ? "Fetching…" : nil
        case .ok, .throttled, .signedOut:
            return nil
        case .rateLimited(let until):
            guard let minutes = minutesUntil(until) else { return "Retrying…" }
            return "Rate limited retrying in \(minutes)m"
        case .offline:
            return "Offline will refresh when reconnected."
        case .authExpired(let message), .failed(let message):
            return message
        }
    }

    var statusIcon: String {
        statusIcon(for: status, isStale: isStale)
    }

    private func statusIcon(for status: Status, isStale: Bool) -> String {
        switch status {
        case .ok, .loading, .throttled: isStale ? "clock" : "checkmark.circle"
        case .signedOut: "person.crop.circle.badge.xmark"
        case .rateLimited: "hourglass"
        case .authExpired: "key"
        case .offline: "wifi.slash"
        case .failed: "exclamationmark.triangle"
        }
    }

    var statusIsWarning: Bool {
        statusIsWarning(for: status, isStale: isStale)
    }

    private func statusIsWarning(for status: Status, isStale: Bool) -> Bool {
        switch status {
        case .signedOut: false
        case .ok, .loading, .throttled: isStale
        case .rateLimited, .authExpired, .offline, .failed: true
        }
    }

    private func minutesUntil(_ date: Date) -> Int? {
        let seconds = date.timeIntervalSince(now)
        guard seconds > 0 else { return nil }
        return max(1, Int((seconds / 60).rounded(.up)))
    }

    private func isStale(lastUpdated: Date?) -> Bool {
        guard let lastUpdated else { return true }
        return now.timeIntervalSince(lastUpdated) > Self.stalenessThreshold
    }
}
