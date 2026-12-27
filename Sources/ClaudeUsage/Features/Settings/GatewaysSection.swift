import SwiftUI
import UsageCore

struct GatewaysSection: View {
    @ObservedObject var gateways: GatewayStore
    @State private var draft: GatewayDraft?

    private var sortedGateways: [TokenGateway] {
        gateways.gateways.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        Section("Gateways") {
            ForEach(sortedGateways) { gateway in
                GatewayAccountRow(
                    title: gateway.name,
                    isConnected: true,
                    buttonTitle: "Edit",
                    action: { draft = GatewayDraft(editing: gateway) }
                )
            }

            GatewayAccountRow(
                title: "Custom",
                isConnected: false,
                buttonTitle: "Add New",
                action: { draft = GatewayDraft() }
            )
        }
        .sheet(item: $draft) { draft in
            GatewayEditor(draft: draft, save: gateways.save, remove: gateways.remove)
        }
    }
}

private struct GatewayAccountRow: View {
    let title: String
    let isConnected: Bool
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isConnected ? Color.green : Color.secondary)
                    .frame(width: 8, height: 8)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
            }

            Spacer()

            Button(buttonTitle, action: action)
                .controlSize(.small)
        }
    }
}

private struct GatewayDraft: Identifiable {
    let id = UUID()
    let original: TokenGateway?
    var name: String
    var address: String
    var apiKey = ""
    var window: TokenWindow

    init(editing original: TokenGateway? = nil) {
        self.original = original
        name = original?.name ?? ""
        address = original?.baseURL.absoluteString ?? ""
        window = original?.window ?? .day
    }

    var gateway: TokenGateway? {
        guard let baseURL = TokenGateway.baseURL(from: address), original != nil || newKey != nil else { return nil }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var gateway = original ?? TokenGateway(name: "", baseURL: baseURL)
        gateway.name = trimmedName.isEmpty ? baseURL.host() ?? address : trimmedName
        gateway.baseURL = baseURL
        gateway.window = window
        return gateway
    }

    var newKey: String? {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private struct GatewayEditor: View {
    @State var draft: GatewayDraft
    let save: (TokenGateway, String?) throws -> Void
    let remove: (TokenGateway) -> Void

    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    private var isCustomWindow: Bool { !TokenWindow.presets.contains(draft.window) }

    var body: some View {
        Form {
            Section {
                TextField("Address", text: $draft.address, prompt: Text("https://llm.example.com"))
                SecureField("API key", text: $draft.apiKey, prompt: Text(draft.original == nil ? "sk-…" : "Unchanged"))
                TextField("Name", text: $draft.name, prompt: Text("Optional"))
                Picker("Time span", selection: $draft.window) {
                    Text("1 hour").tag(TokenWindow.hour)
                    Text("24 hours").tag(TokenWindow.day)
                    Text("7 days").tag(TokenWindow.week)
                    Text("30 days").tag(TokenWindow.month)
                    Divider()
                    Text("Custom").tag(TokenWindow.custom(draft.window.span))
                }
                if isCustomWindow {
                    LabeledContent("Custom span") {
                        HStack(spacing: 4) {
                            TextField("Amount", value: customAmount, format: .number)
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                                .frame(width: 56)
                                .accessibilityLabel("Custom time span amount")
                            Picker("Unit", selection: customUnit) {
                                ForEach(TokenSpan.Unit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                }
            } footer: {
                if let failure {
                    Text(failure)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            if let original = draft.original {
                ToolbarItem(placement: .destructiveAction) {
                    Button("Remove", role: .destructive) {
                        remove(original)
                        dismiss()
                    }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(draft.original == nil ? "Add" : "Save", action: submit)
                    .disabled(draft.gateway == nil)
            }
        }
    }

    private var customAmount: Binding<Int> {
        Binding(
            get: { draft.window.span.amount },
            set: { draft.window = .custom(TokenSpan($0, draft.window.span.unit)) }
        )
    }

    private var customUnit: Binding<TokenSpan.Unit> {
        Binding(
            get: { draft.window.span.unit },
            set: { draft.window = .custom(TokenSpan(draft.window.span.amount, $0)) }
        )
    }

    private func submit() {
        guard let gateway = draft.gateway else { return }
        do {
            try save(gateway, draft.newKey)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}
