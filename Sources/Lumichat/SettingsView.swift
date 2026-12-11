import SwiftUI
#if canImport(LumichatCore)
import LumichatCore
#endif

/// Oddíly nastavení v bočním seznamu.
enum SettingsSection: String, CaseIterable, Identifiable {
    case provider
    case rules
    case behavior
    case mcp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .provider: return "Poskytovatel a model"
        case .rules: return "Pravidla pro agenty"
        case .behavior: return "Chování chatu"
        case .mcp: return "MCP nástroje"
        }
    }

    var icon: String {
        switch self {
        case .provider: return "network"
        case .rules: return "list.bullet.clipboard"
        case .behavior: return "slider.horizontal.3"
        case .mcp: return "hammer"
        }
    }
}

struct SettingsView: View {
    @Environment(ChatViewModel.self) private var viewModel

    private var sectionBinding: Binding<SettingsSection> {
        Binding(
            get: { viewModel.selectedSettingsSection },
            set: { viewModel.selectedSettingsSection = $0 }
        )
    }

    var body: some View {
        NavigationSplitView {
            List(selection: sectionBinding) {
                ForEach(SettingsSection.allCases) { section in
                    Label(section.title, systemImage: section.icon)
                        .tag(section)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 240)
        } detail: {
            switch viewModel.selectedSettingsSection {
            case .provider:
                ProviderSettingsPage()
            case .rules:
                RulesSettingsPage()
            case .behavior:
                BehaviorSettingsPage()
            case .mcp:
                MCPTab()
            }
        }
        .frame(width: 740, height: 540)
    }
}

// MARK: - Poskytovatel a model

private struct ProviderSettingsPage: View {
    @Environment(ChatViewModel.self) private var viewModel
    @Environment(AppSettings.self) private var settings

    private var providerBinding: Binding<ProviderKind> {
        Binding(get: { settings.provider }, set: { settings.provider = $0 })
    }
    private var apiKeyBinding: Binding<String> {
        Binding(get: { viewModel.apiKeyDraft }, set: { viewModel.apiKeyDraft = $0 })
    }
    private var settingsModelPickerBinding: Binding<Bool> {
        Binding(get: { viewModel.showSettingsModelPicker }, set: { viewModel.showSettingsModelPicker = $0 })
    }

    var body: some View {
        Form {
            Section("Poskytovatel") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Výchozí poskytovatel")
                        .font(.callout.weight(.medium))
                    Picker("", selection: providerBinding) {
                        ForEach(ProviderKind.allCases, id: \.rawValue) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }
                .onChange(of: settings.provider) { _, newProvider in
                    if newProvider == .openRouter && viewModel.openRouterModelsCache.isEmpty {
                        viewModel.loadOpenRouterModels()
                    }
                    viewModel.apiKeyDraft = ""
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("API klíč (\(settings.provider.displayName))")
                        .font(.callout.weight(.medium))
                    HStack(spacing: 8) {
                        SecureField("Vložte klíč", text: apiKeyBinding)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { saveKey() }
                        Button("Uložit") { saveKey() }
                            .disabled(viewModel.apiKeyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                        if viewModel.apiKey(for: settings.provider) != nil {
                            Button("Smazat", role: .destructive) {
                                viewModel.deleteAPIKey(for: settings.provider)
                                viewModel.apiKeyDraft = ""
                            }
                        }
                    }
                    if viewModel.apiKey(for: settings.provider) != nil {
                        Label(viewModel.apiKeySavedConfirmation ? "Právě uloženo." : "Klíč je uložený.", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Text("Klíč se ukládá bezpečně do systému (Keychain), nikdy do souboru.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Výchozí model") {
                modelRow
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: settingsModelPickerBinding) {
            ModelPickerView(provider: settings.provider, currentProvider: settings.provider, currentModel: settings.model(for: settings.provider)) { model, provider in
                settings.provider = provider
                settings.setModel(model.id, for: provider)
                if viewModel.selectedConversation?.provider == provider {
                    viewModel.setModel(model.id)
                }
            }
        }
        .onAppear {
            if settings.provider == .openRouter && viewModel.openRouterModelsCache.isEmpty {
                viewModel.loadOpenRouterModels()
            }
        }
    }

    @ViewBuilder
    private var modelRow: some View {
        LabeledContent("Model") {
            HStack(spacing: 8) {
                Text(settings.model(for: settings.provider))
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Vybrat…") { viewModel.showSettingsModelPicker = true }
                if settings.provider == .openRouter {
                    Button {
                        viewModel.loadOpenRouterModels()
                    } label: {
                        if viewModel.isLoadingModels {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.borderless)
                    .help("Načíst aktuální seznam z OpenRouter API")
                    .accessibilityLabel("Načíst modely z OpenRouter API")
                    .disabled(viewModel.isLoadingModels)
                }
                Button {
                    settings.toggleFavorite(provider: settings.provider, model: settings.model(for: settings.provider))
                } label: {
                    Image(systemName: settings.isFavorite(provider: settings.provider, model: settings.model(for: settings.provider)) ? "star.fill" : "star")
                }
                .buttonStyle(.borderless)
                .help("Přidat/odebrat oblíbený model")
                .accessibilityLabel("Přidat nebo odebrat oblíbený model")
            }
        }
        Text("Nový chat začne s tímto modelem. V každém chatu jde poskytovatel i model změnit u psacího okna.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func saveKey() {
        viewModel.saveAPIKey(viewModel.apiKeyDraft, for: settings.provider)
        viewModel.apiKeyDraft = ""
        viewModel.apiKeySavedConfirmation = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            viewModel.apiKeySavedConfirmation = false
        }
    }
}

// MARK: - Pravidla pro agenty

private extension View {
    /// Víceřádkové pole pravidla s vnitřním odsazením textu od okrajů rámečku.
    func ruleTextEditor(height: CGFloat) -> some View {
        font(.callout)
            .frame(height: height)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
    }
}

private struct RulesSettingsPage: View {
    @Environment(ChatViewModel.self) private var viewModel
    @Environment(AppSettings.self) private var settings

    private var newRuleBinding: Binding<String> {
        Binding(get: { viewModel.newRuleDraft }, set: { viewModel.newRuleDraft = $0 })
    }

    private func ruleTextBinding(for id: UUID) -> Binding<String> {
        Binding(
            get: { settings.agentRules.first(where: { $0.id == id })?.text ?? "" },
            set: { if let index = settings.agentRules.firstIndex(where: { $0.id == id }) { settings.agentRules[index].text = $0 } }
        )
    }

    private func ruleEnabledBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { settings.agentRules.first(where: { $0.id == id })?.isEnabled ?? false },
            set: { if let index = settings.agentRules.firstIndex(where: { $0.id == id }) { settings.agentRules[index].isEnabled = $0 } }
        )
    }

    private func addRule() {
        let text = viewModel.newRuleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        settings.agentRules.append(AgentRule(text: text))
        viewModel.newRuleDraft = ""
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Pravidla pro agenty")
                        .font(.title3.weight(.semibold))
                    Text("Instrukce, které aplikace přiloží ke každé konverzaci. Můžeš jich mít libovolné množství — každé pravidlo jde zvlášť zapnout, vypnout, upravit nebo smazat.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                if settings.agentRules.isEmpty {
                    Text("Zatím žádná pravidla. Přidej první instrukci níže.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }

                ForEach(settings.agentRules) { rule in
                    HStack(alignment: .top, spacing: 8) {
                        Toggle("", isOn: ruleEnabledBinding(for: rule.id))
                            .labelsHidden()
                            .help(rule.isEnabled ? "Pravidlo je zapnuté" : "Pravidlo je vypnuté")
                        TextEditor(text: ruleTextBinding(for: rule.id))
                            .ruleTextEditor(height: 52)
                            .accessibilityLabel("Pravidlo")
                        Button(role: .destructive) {
                            settings.agentRules.removeAll { $0.id == rule.id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("Smazat pravidlo")
                        .accessibilityLabel("Smazat pravidlo")
                    }
                    .padding(8)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Nová instrukce")
                        .font(.callout.weight(.semibold))
                    Text("Například: Piš stručně, srozumitelně a netechnicky. Když něco vysvětluješ, řekni hlavně, co to znamená pro mě.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .trailing, spacing: 8) {
                        TextEditor(text: newRuleBinding)
                            .ruleTextEditor(height: 64)
                            .accessibilityLabel("Nová instrukce")
                        Button("Přidat") { addRule() }
                            .disabled(viewModel.newRuleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Text("Zapnutá pravidla se posílají modelu na začátku každé konverzace. Změna platí od další zprávy.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Chování chatu

private struct BehaviorSettingsPage: View {
    @Environment(ChatViewModel.self) private var viewModel
    @Environment(AppSettings.self) private var settings

    private var temperatureEnabledBinding: Binding<Bool> {
        Binding(get: { settings.temperatureEnabled }, set: { settings.temperatureEnabled = $0 })
    }
    private var temperatureBinding: Binding<Double> {
        Binding(get: { settings.temperature }, set: { settings.temperature = $0 })
    }
    private var showToolDetailsBinding: Binding<Bool> {
        Binding(get: { settings.showToolDetails }, set: { settings.showToolDetails = $0 })
    }

    var body: some View {
        Form {
            Section {
                Toggle("Zobrazovat podrobnosti nástrojů", isOn: showToolDetailsBinding)
                Text("Když je vypnuto, u nástrojů se v chatu ukazují jen stručné kroky. Plný výstup (např. obsah souborů) lze rozbalit u jednotlivé zprávy přímo v chatu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Nástroje v chatu")
            }

            Section {
                Toggle("Vlastní teplota", isOn: temperatureEnabledBinding)
                Text("Teplota určuje, jak moc má model improvizovat. Pro běžné použití stačí nechat vypnuté.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if settings.temperatureEnabled {
                    HStack {
                        Slider(value: temperatureBinding, in: 0...2, step: 0.1)
                        Text(settings.temperature, format: .number.precision(.fractionLength(1)))
                            .frame(width: 44)
                            .monospacedDigit()
                    }
                }
            } header: {
                Text("Teplota odpovědí")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - MCP

private struct MCPTab: View {
    @Environment(ChatViewModel.self) private var viewModel

    var body: some View {
        Form {
            Section {
                Text("Servery běží lokálně na tvém počítači. Používej jen příkazy, kterým důvěřuješ — poběží s tvými oprávněními.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            ForEach(Array(viewModel.mcpConfigDraft.servers.enumerated()), id: \.offset) { index, server in
                Section {
                    serverEditor(index: index, server: server)
                } header: {
                    Text(server.name.isEmpty ? "Server" : server.name)
                }
            }

            Section {
                HStack(spacing: 8) {
                    Button {
                        viewModel.mcpConfigDraft.servers.append(MCPServerConfig(
                            name: "nový-server",
                            command: "npx",
                            args: ["-y", "package-name"],
                            enabled: false
                        ))
                    } label: { Label("Přidat server", systemImage: "plus") }

                    Spacer()

                    if viewModel.mcpIsTesting { ProgressView().controlSize(.small) }
                    Button("Testovat připojení") {
                        saveConfig(reconnect: false)
                        Task {
                            viewModel.mcpIsTesting = true
                            await viewModel.testMCP()
                            viewModel.mcpIsTesting = false
                        }
                    }
                    Button("Uložit a znovu připojit") { saveConfig(reconnect: true) }
                        .keyboardShortcut(.defaultAction)
                }
                if viewModel.mcpSavedNote {
                    Text("Uloženo a znovu připojeno k zapnutým serverům.")
                        .font(.caption).foregroundStyle(.green)
                }
            } footer: {
                Text("Příklad: příkaz `npx`, argumenty `-y, @modelcontextprotocol/server-filesystem, /Users/vas/adresar`. Po uložení tě aplikace u každého volání nástroje požádá o povolení — můžeš ho nastavit natrvalo. Konfigurace: ~/Library/Application Support/Lumichat/mcp.json")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            viewModel.mcpConfigDraft = MCPConfigFile.load()
        }
    }

    private func serverEditor(index: Int, server: MCPServerConfig) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Název serveru", text: binding(index, \.name))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                Toggle("", isOn: binding(index, \.enabled)).labelsHidden()
                Text(server.enabled ? "zapnuto" : "vypnuto")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(role: .destructive) {
                    viewModel.mcpConfigDraft.servers.remove(at: index)
                } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Odebrat server")
                .accessibilityLabel("Odebrat server")
            }
            LabeledContent("Příkaz") {
                TextField("python3, npx nebo úplná cesta", text: binding(index, \.command))
                    .font(.system(.body, design: .monospaced))
            }
            LabeledContent("Argumenty") {
                TextField("-y, název-balíčku, /cesta/projektu", text: argsBinding(index: index))
                    .font(.system(.body, design: .monospaced))
            }
            LabeledContent("Prostředí") {
                TextField("KEY=hodnota, DALŠÍ=hodnota", text: envBinding(index: index))
                    .font(.system(.body, design: .monospaced))
            }
            statusRow(for: server.name)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func statusRow(for name: String) -> some View {
        if let status = viewModel.mcpStatuses.first(where: { $0.name == name }) {
            if let error = status.error, !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            } else if !status.tools.isEmpty {
                Label("Nástroje: \(status.tools.joined(separator: ", "))", systemImage: "hammer")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func binding<T>(_ index: Int, _ keyPath: WritableKeyPath<MCPServerConfig, T>) -> Binding<T> {
        Binding(
            get: { viewModel.mcpConfigDraft.servers[index][keyPath: keyPath] },
            set: { viewModel.mcpConfigDraft.servers[index][keyPath: keyPath] = $0 }
        )
    }

    private func argsBinding(index: Int) -> Binding<String> {
        Binding(
            get: { viewModel.mcpConfigDraft.servers[index].args.joined(separator: ", ") },
            set: { value in
                viewModel.mcpConfigDraft.servers[index].args = value
                    .split(separator: ",", omittingEmptySubsequences: true)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }
        )
    }

    private func envBinding(index: Int) -> Binding<String> {
        Binding(
            get: {
                viewModel.mcpConfigDraft.servers[index].env
                    .sorted { $0.key < $1.key }
                    .map { "\($0.key)=\($0.value)" }
                    .joined(separator: ", ")
            },
            set: { value in
                var env: [String: String] = [:]
                for pair in value.split(separator: ",", omittingEmptySubsequences: true) {
                    let parts = pair.split(separator: "=", maxSplits: 1)
                    if parts.count == 2 {
                        env[String(parts[0]).trimmingCharacters(in: .whitespaces)] =
                            String(parts[1]).trimmingCharacters(in: .whitespaces)
                    }
                }
                viewModel.mcpConfigDraft.servers[index].env = env
            }
        )
    }

    private func saveConfig(reconnect: Bool) {
        try? viewModel.mcpConfigDraft.save()
        viewModel.reloadMCP(connect: reconnect)
        viewModel.mcpSavedNote = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            viewModel.mcpSavedNote = false
        }
    }
}
