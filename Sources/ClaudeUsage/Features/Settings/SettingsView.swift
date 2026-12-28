import KeyboardShortcuts
import SwiftUI
import UsageCore

struct SettingsView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var launchAtLogin: LaunchAtLoginModel

    var body: some View {
        Form {
            Section("General") {
                Picker("Check every", selection: $store.pollInterval) {
                    Text(" 5 minutes").tag(TimeInterval(5 * 60))
                    Text("10 minutes").tag(TimeInterval(10 * 60))
                    Text("15 minutes").tag(TimeInterval(15 * 60))
                    Text("30 minutes").tag(TimeInterval(30 * 60))
                    Text("60 minutes").tag(TimeInterval(60 * 60))
                }

                Toggle(
                    "Launch at login",
                    isOn: Binding(
                        get: { launchAtLogin.isEnabled },
                        set: { launchAtLogin.setEnabled($0) }
                    )
                )

                if let errorMessage = launchAtLogin.errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section("Keyboard Shortcut") {
                KeyboardShortcuts.Recorder("Toggle menu", name: .toggleMenu)
            }

            Section {
                ForEach(UsageProvider.allCases, id: \.self) { provider in
                    CreditSettingsRow(provider: provider, store: store)
                }
            } header: {
                HStack(spacing: PlacementToggles.columnSpacing) {
                    Text("Credits")
                    Spacer()
                    ForEach(GaugePlacement.allCases, id: \.self) { placement in
                        Text(placement.columnTitle)
                            .font(.system(size: 11))
                            .frame(width: PlacementToggles.columnWidth)
                    }
                }
            }

            AppearanceSection(store: store, gateways: store.gatewayStore)

            Section("Claude Account") {
                AccountRow(
                    isSignedIn: store.claudeIsSignedIn,
                    isSigningIn: store.isSigningInClaude,
                    isSigningOut: store.isSigningOutClaude,
                    connectedTitle: store.claudeEmail ?? "Connected",
                    disconnectedDetail: "Sign in with your browser to track Claude usage limits",
                    feedback: store.claudeAuthFeedback,
                    signIn: { store.signInClaude() },
                    signOut: { store.signOutClaude() },
                    cancelSignIn: { store.cancelClaudeSignIn() }
                )
            }

            Section("OpenAI Account") {
                AccountRow(
                    isSignedIn: store.codexIsSignedIn,
                    isSigningIn: store.isSigningInCodex,
                    isSigningOut: store.isSigningOutCodex,
                    connectedTitle: store.codexEmail ?? "Connected",
                    disconnectedDetail: "Sign in with your browser to track Codex / ChatGPT limits",
                    feedback: store.codexAuthFeedback,
                    signIn: { store.signInCodex() },
                    signOut: { store.signOutCodex() },
                    cancelSignIn: { store.cancelCodexSignIn() }
                )
            }

            Section("Antigravity Account") {
                AccountRow(
                    isSignedIn: store.antigravityIsSignedIn,
                    isSigningIn: store.isSigningInAntigravity,
                    isSigningOut: store.isSigningOutAntigravity,
                    connectedTitle: store.antigravityEmail ?? "Connected",
                    disconnectedDetail: "Sign in with your browser to track Antigravity limits",
                    feedback: store.antigravityAuthFeedback,
                    signIn: { store.signInAntigravity() },
                    signOut: { store.signOutAntigravity() },
                    cancelSignIn: { store.cancelAntigravitySignIn() }
                )
            }

            GatewaysSection(gateways: store.gatewayStore)
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .background(WindowInitialFocus())
        .onAppear {
            launchAtLogin.refresh()
            Task { await store.refreshAuthState() }
        }
    }
}

private struct CreditSettingsRow: View {
    let provider: UsageProvider
    @ObservedObject var store: UsageStore

    private var preference: CreditDisplayPreference { store.creditDisplaySettings[provider] }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: PlacementToggles.columnSpacing) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.displayName)
                    Text(CreditFormatter.text(for: store.credits(for: provider)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                PlacementToggles(
                    label: "\(provider.displayName) credits",
                    placements: preference.placements,
                    setShown: { store.setCredits(provider, shown: $0, in: $1) }
                )
            }

            if preference.placements.contains(.menuBar), store.credits(for: provider)?.isUnlimited != true {
                HStack {
                    Text("Full gauge")
                    Spacer()
                    TextField(
                        "Amount",
                        value: Binding(
                            get: { preference.resolvedFullGaugeAmount(for: store.credits(for: provider)) },
                            set: { store.setCreditGaugeAmount($0, for: provider) }
                        ),
                        format: .number.precision(.fractionLength(0...2))
                    )
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 90)
                    .accessibilityLabel("\(provider.displayName) full gauge amount")
                    Text(store.credits(for: provider)?.currency ?? (provider == .claude ? "currency units" : "credits"))
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                if preference.fullGaugeAmount == nil {
                    Text("Tracking the current credit balance.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button("Use current balance") {
                        store.setCreditGaugeAmount(nil, for: provider)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
        }
    }
}

private struct AppearanceSection: View {
    private struct Item: Identifiable {
        let id: String
        let title: String
        let placements: Set<GaugePlacement>
        let setShown: (Bool, GaugePlacement) -> Void
    }

    @ObservedObject var store: UsageStore
    @ObservedObject var gateways: GatewayStore

    private var items: [Item] {
        let limitItems = store.gaugeLayout.entries.map { entry in
            Item(
                id: "limit/\(entry.id)",
                title: "\(entry.provider.displayName): \(entry.title)",
                placements: entry.placements,
                setShown: { store.setGauge(entry.id, shown: $0, in: $1) }
            )
        }
        let gatewayItems = gateways.gateways.map { gateway in
            Item(
                id: "gateway/\(gateway.id.uuidString)",
                title: "\(gateway.name): Token usage",
                placements: gateway.placements,
                setShown: { gateways.setShown($0, in: $1, for: gateway) }
            )
        }

        return (limitItems + gatewayItems).sorted { left, right in
            let order = left.title.localizedStandardCompare(right.title)
            if order != .orderedSame { return order == .orderedAscending }
            return left.id < right.id
        }
    }

    var body: some View {
        Section {
            if items.isEmpty {
                Text("Sign in to an account or add a gateway to choose what to show.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(items) { item in
                    AppearanceRow(
                        title: item.title,
                        placements: item.placements,
                        setShown: item.setShown
                    )
                }
            }
        } header: {
            HStack(spacing: PlacementToggles.columnSpacing) {
                Text("Appearance")
                Spacer()
                ForEach(GaugePlacement.allCases, id: \.self) { placement in
                    Text(placement.columnTitle)
                        .font(.system(size: 11))
                        .frame(width: PlacementToggles.columnWidth)
                }
            }
        }
    }
}

private struct AppearanceRow: View {
    let title: String
    let placements: Set<GaugePlacement>
    let setShown: (Bool, GaugePlacement) -> Void

    var body: some View {
        HStack(spacing: PlacementToggles.columnSpacing) {
            Text(title)
                .font(.system(size: 13))

            Spacer()

            PlacementToggles(
                label: title,
                placements: placements,
                setShown: setShown
            )
        }
    }
}

struct PlacementToggles: View {
    static let columnWidth: CGFloat = 36
    static let columnSpacing: CGFloat = 8

    let label: String
    let placements: Set<GaugePlacement>
    let setShown: (Bool, GaugePlacement) -> Void

    var body: some View {
        ForEach(GaugePlacement.allCases, id: \.self) { placement in
            Toggle(
                "\(label): \(placement.accessibilityTitle)",
                isOn: Binding(get: { placements.contains(placement) }, set: { setShown($0, placement) })
            )
            .toggleStyle(.checkbox)
            .labelsHidden()
            .help(placement.accessibilityTitle)
            .frame(width: Self.columnWidth)
        }
    }
}

extension GaugePlacement {
    var columnTitle: String {
        switch self {
        case .menuBar: "Bar"
        case .menu: "Menu"
        }
    }

    fileprivate var accessibilityTitle: String {
        switch self {
        case .menuBar: "Show in menu bar"
        case .menu: "Show in menu"
        }
    }
}

private struct AccountRow: View {
    let isSignedIn: Bool
    let isSigningIn: Bool
    let isSigningOut: Bool
    let connectedTitle: String
    let disconnectedDetail: String
    let feedback: UsageStore.AuthFeedback?
    let signIn: () -> Void
    let signOut: () -> Void
    let cancelSignIn: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(indicatorColor)
                            .frame(width: 8, height: 8)
                        Text(title)
                            .font(.system(size: 13, weight: .medium))
                    }
                    if !isSignedIn {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer()

                controls
            }

            if let feedback {
                Text(feedback.message)
                    .font(.callout)
                    .foregroundStyle(feedback.kind == .failure ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        if isSigningIn {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Button("Cancel", action: cancelSignIn)
                    .controlSize(.small)
            }
        } else if isSigningOut {
            ProgressView()
                .controlSize(.small)
        } else if isSignedIn {
            Button("Sign Out", action: signOut)
                .controlSize(.small)
        } else {
            Button("Sign In…", action: signIn)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }

    private var title: String {
        if isSigningIn { return "Signing In…" }
        if isSigningOut { return "Signing Out…" }
        return isSignedIn ? connectedTitle : "Not Connected"
    }

    private var detail: String {
        if isSigningIn { return "Finish signing in in your browser, then return here." }
        if isSigningOut { return "Removing the saved sign-in…" }
        if !isSignedIn { return disconnectedDetail } else { return "" }
    }

    private var indicatorColor: Color {
        if isSigningIn || isSigningOut { return .orange }
        return isSignedIn ? .green : .secondary
    }
}
