import SwiftUI
#if canImport(LumichatCore)
import LumichatCore
#endif

struct SettingsView: View {
    @Environment(ChatViewModel.self) private var viewModel
    @Environment(AppSettings.self) private var settings

    var body: some View {
        TabView {
            GeneralSettingsTab()
                .tabItem { Label("Obecné", systemImage: "gearshape") }
            MCPTab()
                .tabItem { Label("MCP nástroje", systemImage: "hammer") }
        }
        .frame(width: 600, height: 460)
    }
}

// MARK: - Obecné

private struct GeneralSettingsTab: View {
    @Environment(ChatViewModel.self) private var viewModel
    @Environment(AppSettings.self) private var settings

    private var providerBinding: Binding<ProviderKind> {
        Binding(get: { settings.provider }, set: { settings.provider = $0 })
    }
    private var systemPromptBinding: Binding<String> {
        Binding(get: { settings.systemPrompt }, set: { settings.systemPrompt = $0 })
    }
    private var temperatureEnabledBinding: Binding<Bool> {
        Binding(get: { settings.temperatureEnabled }, set: { settings.temperatureEnabled = $0 })
    }
    private var temperatureBinding: Binding<Double> {
        Binding(get: { settings.temperature }, set: { settings.temperature = $0 })
    }
    private var showToolDetailsBinding: Binding<Bool> {
        Binding(get: { settings.showToolDetails }, set: { settings.showToolDetails = $0 })
    }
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
    private var apiKeyBinding: Binding<String> {
        Binding(get: { viewModel.apiKeyDraft }, set: { viewModel.apiKeyDraft = $0 })
    }
    private var settingsModelPickerBinding: Binding<Bool> {
        Binding(get: { viewModel.showSettingsModelPicker }, set: { viewModel.showSettingsModelPicker = $0 })
    }

    private var modelBinding: Binding<String> {
        Binding(
            get: { settings.model(for: settings.provider) },
            set: { settings.setModel($0, for: settings.provider) }
        )
    }

    var body: some View {
        Form {
            Section("Poskytovatel") {
                Picker("Výchozí poskytovatel", selection: providerBinding) {
                    ForEach(ProviderKind.allCases, id: \.rawValue) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: settings.provider) { _, newProvider in
                    if newProvider == .openRouter && viewModel.openRouterModelsCache.isEmpty {
                        viewModel.loadOpenRouterModels()
                    }
                    viewModel.apiKeyDraft = ""
                }

                HStack {
                    SecureField("API klíč (\(settings.provider.displayName))", text: apiKeyBinding)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { saveKey() }
                    Button("Uložit") { saveKey() }
                    if viewModel.apiKey(for: settings.provider) != nil {
                        Button("Smazat", role: .destructive) {
                            viewModel.deleteAPIKey(for: settings.provider)
                            viewModel.apiKeyDraft = ""
                        }
                    }
                }
                if viewModel.apiKey(for: settings.provider) != nil {
                    Label(viewModel.apiKeySavedConfirmation ? "Právě uloženo do Keychain." : "API klíč je uložený v Keychain.", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                } else {
                    Text("Klíč se ukládá do Keychain, nikdy do souboru ani do nastavení aplikace.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                modelRow
            }

            Section("Chování") {
                LabeledContent("Systémový prompt") {
                    TextEditor(text: systemPromptBinding)
                        .frame(height: 96)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
                }
                Toggle("Zobrazovat podrobnosti nástrojů", isOn: showToolDetailsBinding)
                Text("Když je vypnuto, u nástrojů se v chatu ukazují jen stručné kroky (název + krátké shrnutí). Plný výstup — např. obsah přečtených souborů — zůstává skrytý; jednotlivý výsledek lze rozbalit přímo v chatu.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Vlastní teplota", isOn: temperatureEnabledBinding)
                if settings.temperatureEnabled {
                    HStack {
                        Slider(value: temperatureBinding, in: 0...2, step: 0.1)
                        Text(settings.temperature, format: .number.precision(.fractionLength(1)))
                            .frame(width: 32)
                            .monospacedDigit()
                    }
                }
            }

            Section("Pravidla pro agenty") {
                if settings.agentRules.isEmpty {
                    Text("Zatím žádná pravidla. Přidej první instrukci níže — bude platit pro všechny konverzace.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(settings.agentRules) { rule in
                    HStack(spacing: 8) {
                        Toggle("", isOn: ruleEnabledBinding(for: rule.id))
                            .labelsHidden()
                            .help(rule.isEnabled ? "Pravidlo je zapnuté" : "Pravidlo je vypnuté")
                        TextField("Pravidlo", text: ruleTextBinding(for: rule.id))
                            .textFieldStyle(.roundedBorder)
                        Button(role: .destructive) {
                            settings.agentRules.removeAll { $0.id == rule.id }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help("Smazat pravidlo")
                        .accessibilityLabel("Smazat pravidlo")
                    }
                }
                HStack(spacing: 8) {
                    TextField("Nová instrukce… (např. Piš stručně a srozumitelně)", text: newRuleBinding)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addRule() }
                    Button("Přidat") { addRule() }
                        .disabled(viewModel.newRuleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text("Zapnutá pravidla se posílají modelu na začátku každé konverzace. Můžeš je kdykoli upravit, vypnout nebo smazat — změna platí od další zprávy.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
        Text("Nový chat použije tenhle model. V každém chatu jde poskytovatel i model změnit liště u psacího okna.")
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

// MARK: - MCP

private struct MCPTab: View {
    @Environment(ChatViewModel.self) private var viewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("MCP servery běží lokálně jako procesy (stdio). Příkaz musí být důvěryhodný – poběží s vašimi právy. Konfigurace: ~/Library/Application Support/Lumichat/mcp.json")
                .font(.caption)
                .foregroundStyle(.secondary)

            List {
                ForEach(Array(viewModel.mcpConfigDraft.servers.enumerated()), id: \.offset) { index, server in
                    serverEditor(index: index, server: server)
                }
            }
            .frame(maxHeight: 260)

            HStack {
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
                Text("Uloženo. Znovu připojeno k zapnutým serverům.")
                    .font(.caption).foregroundStyle(.green)
            }
            Text("Příklad: příkaz `npx`, argumenty `-y, @modelcontextprotocol/server-filesystem, /Users/vas/adresar`. Po uložení zeptá aplikace na povolení každého volání nástroje – volbu lze nastavit natrvalo.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .onAppear {
            viewModel.mcpConfigDraft = MCPConfigFile.load()
        }
    }

    private func serverEditor(index: Int, server: MCPServerConfig) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Název", text: binding(index, \.name))
                    .frame(width: 130)
                Toggle("", isOn: binding(index, \.enabled)).labelsHidden()
                Text(server.enabled ? "zapnuto" : "vypnuto")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(role: .destructive) {
                    viewModel.mcpConfigDraft.servers.remove(at: index)
                } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
            }
            Text("Příkaz").font(.caption).foregroundStyle(.secondary)
            TextField("python3, npx nebo úplná cesta", text: binding(index, \.command))
                .font(.system(.body, design: .monospaced))
            Text("Argumenty (oddělené čárkou)").font(.caption).foregroundStyle(.secondary)
            TextField("-y, název-balíčku, /cesta/projektu", text: argsBinding(index: index))
                .font(.system(.body, design: .monospaced))
            Text("Proměnné prostředí (nepovinné)").font(.caption).foregroundStyle(.secondary)
            TextField("KEY=hodnota, DALŠÍ=hodnota", text: envBinding(index: index))
                .font(.system(.body, design: .monospaced))
            statusRow(for: server.name)
        }
        .padding(.vertical, 4)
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
