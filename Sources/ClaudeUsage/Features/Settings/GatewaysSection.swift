import SwiftUI
import UsageCore

struct GatewaysSection: View {
    @ObservedObject var gateways: GatewayStore
    @State private var draft: GatewayDraft?

    var body: some View {
        Section {
            ForEach(gateways.gateways) { gateway in
                GatewayRow(gateway: gateway, gateways: gateways) { draft = GatewayDraft(editing: gateway) }
            }

            HStack {
                if gateways.gateways.isEmpty {
                    Text("Configure custom gateway")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Add…") { draft = GatewayDraft() }
                    .controlSize(.small)
                    .accessibilityLabel("Add gateway")
            }
        } header: {
            HStack(spacing: GaugeRow.columnSpacing) {
                Text("Custom Gateway")
                Spacer()
                if !gateways.gateways.isEmpty {
                    ForEach(GaugePlacement.allCases, id: \.self) { placement in
                        Text(placement.columnTitle)
                            .font(.system(size: 11))
                            .frame(width: GaugeRow.columnWidth)
                    }
                }
            }
        }
        .sheet(item: $draft) { draft in
            GatewayEditor(draft: draft, save: gateways.save)
        }
    }
}

private struct GatewayRow: View {
    let gateway: TokenGateway
    @ObservedObject var gateways: GatewayStore
    let edit: () -> Void

    private var reading: GatewayStore.Reading { gateways.reading(for: gateway) }
    private var isCustom: Bool { !TokenWindow.presets.contains(gateway.window) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: GaugeRow.columnSpacing) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(gateway.name)
                    Text(reading.failure ?? reading.count.map(TokenFormatter.total) ?? " ")
                        .font(.caption)
                        .foregroundStyle(reading.failure == nil ? Color.secondary : Color.red)
                }
                Spacer()
                PlacementToggles(
                    label: "\(gateway.name)",
                    placements: gateway.placements,
                    setShown: { gateways.setShown($0, in: $1, for: gateway) }
                )
            }

            HStack {
                Button("Edit…", action: edit)
                Button("Remove") { gateways.remove(gateway) }
                Spacer()
                if isCustom { customSpan }
                Picker("Time span", selection: window) {
                    Text("1 hour").tag(TokenWindow.hour)
                    Text("24 hours").tag(TokenWindow.day)
                    Text("7 days").tag(TokenWindow.week)
                    Text("30 days").tag(TokenWindow.month)
                    Divider()
                    Text("Custom").tag(TokenWindow.custom(gateway.window.span))
                }
                .labelsHidden()
                .fixedSize()
                .help("Time span")
            }
            .font(.caption)
            .controlSize(.small)
        }
    }

    private var customSpan: some View {
        HStack(spacing: 4) {
            TextField("Amount", value: amount, format: .number)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 44)
                .accessibilityLabel("\(gateway.name) custom time span")
            Picker("Unit", selection: unit) {
                ForEach(TokenSpan.Unit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private var window: Binding<TokenWindow> {
        Binding(get: { gateway.window }, set: { gateways.setWindow($0, for: gateway) })
    }

    private var amount: Binding<Int> {
        Binding(
            get: { gateway.window.span.amount },
            set: { gateways.setWindow(.custom(TokenSpan($0, gateway.window.span.unit)), for: gateway) }
        )
    }

    private var unit: Binding<TokenSpan.Unit> {
        Binding(
            get: { gateway.window.span.unit },
            set: { gateways.setWindow(.custom(TokenSpan(gateway.window.span.amount, $0)), for: gateway) }
        )
    }
}

private struct GatewayDraft: Identifiable {
    let original: TokenGateway?
    var name: String
    var address: String
    var apiKey = ""

    var id: UUID? { original?.id }

    init(editing original: TokenGateway? = nil) {
        self.original = original
        name = original?.name ?? ""
        address = original?.baseURL.absoluteString ?? ""
    }

    var gateway: TokenGateway? {
        guard let baseURL = TokenGateway.baseURL(from: address), original != nil || newKey != nil else { return nil }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var gateway = original ?? TokenGateway(name: "", baseURL: baseURL)
        gateway.name = trimmedName.isEmpty ? baseURL.host() ?? address : trimmedName
        gateway.baseURL = baseURL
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

    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                TextField("Address", text: $draft.address, prompt: Text("https://llm.example.com"))
                SecureField("API key", text: $draft.apiKey, prompt: Text(draft.original == nil ? "sk-…" : "Unchanged"))
                TextField("Name", text: $draft.name, prompt: Text("Optional"))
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
            ToolbarItem(placement: .confirmationAction) {
                Button(draft.original == nil ? "Add" : "Save", action: submit)
                    .disabled(draft.gateway == nil)
            }
        }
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
