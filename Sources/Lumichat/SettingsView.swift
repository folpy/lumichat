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
                    viewModel.loadModelsIfNeeded(for: newProvider)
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
            viewModel.loadModelsIfNeeded(for: settings.provider)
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
                if settings.provider.hasDynamicModels {
                    Button {
                        viewModel.loadModels(for: settings.provider)
                    } label: {
                        if viewModel.isLoadingModels(for: settings.provider) {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.borderless)
                    .help("Načíst aktuální seznam z \(settings.provider.displayName) API")
                    .accessibilityLabel("Načíst modely z \(settings.provider.displayName) API")
                    .disabled(viewModel.isLoadingModels(for: settings.provider))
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
    // Stav rozbalení karet drží viewModel (bez @State – projekt se kompiluje bez Xcode maker).

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("MCP nástroje")
                        .font(.title3.weight(.semibold))
                    Text("Díky nim umí chat další věci – třeba procházet web v Chrome, pracovat se soubory nebo používat jiné služby. Běžné použití je jednoduché: server zapni, ulož a je to.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("Lokální servery běží na tvém počítači s tvými oprávněními, vzdálené na internetu – přidávej jen servery, kterým důvěřuješ.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if viewModel.mcpConfigDraft.servers.isEmpty {
                    Text("Zatím žádný MCP server. Chrome DevTools MCP se přidá sám, když systém najde nainstalovaný Chrome a npx – jinak ho přidej tlačítkem níže, nebo přidej vlastní lokální server, anebo vzdálený server přes URL a token. Běžné nastavení obstará předvolba a technické údaje najdeš schované přímo v kartě serveru.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }

                // Identita podle ID serveru, ne pozice v seznamu – pozicové vazby
                // při přidání/odebrání serveru sahaly po neexistující položce a aplikace spadla.
                ForEach(viewModel.mcpConfigDraft.servers) { server in
                    serverCard(server: server)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        if !viewModel.mcpConfigDraft.servers.contains(where: \.isChromeDevTools) {
                            Button {
                                viewModel.addChromeDevToolsMCP()
                            } label: { Label("Přidat Chrome (prohlížeč)", systemImage: "safari") }
                                .help("Oficiální Chrome DevTools MCP od Googlu – chat pak umí otevírat stránky, klikat, vyplňovat formuláře a dělat screenshoty")
                        }
                        Button {
                            viewModel.addCustomMCPServer()
                        } label: { Label("Přidat vlastní server", systemImage: "plus") }
                        Button {
                            viewModel.addRemoteMCPServer()
                        } label: { Label("Přidat vzdálený server", systemImage: "globe") }
                        .help("Server běží na internetu – stačí jeho adresa (URL) a případný token")
                        Spacer()
                    }

                    HStack(spacing: 8) {
                        if viewModel.mcpIsTesting {
                            ProgressView().controlSize(.small)
                            Text("Testuji připojení…").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Otestovat připojení") {
                            saveConfig(reconnect: false)
                            Task {
                                viewModel.mcpIsTesting = true
                                await viewModel.testMCP()
                                viewModel.mcpIsTesting = false
                            }
                        }
                        .disabled(viewModel.mcpIsTesting)
                        Button("Uložit a znovu připojit") { saveConfig(reconnect: true) }
                            .keyboardShortcut(.defaultAction)
                            .buttonStyle(.borderedProminent)
                    }
                    if viewModel.mcpSavedNote {
                        Text("Uloženo. Zapnuté servery se znovu připojily.")
                            .font(.caption).foregroundStyle(.green)
                    }
                    Text("Volání nástrojů v chatu schvaluješ u psacího okna (výchozí režim se ptá před každým voláním). Podrobnosti: konfiguraci drží soubor ~/Library/Application Support/Lumichat/mcp.json.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            viewModel.mcpConfigDraft = MCPConfigFile.load()
        }
    }

    private func serverSubtitle(_ server: MCPServerConfig) -> String {
        if server.isChromeDevTools {
            return "Chat může otevírat stránky, klikat, vyplňovat formuláře a dělat screenshoty."
        }
        if server.isRemote {
            return "Vzdálený MCP server – připojuje se přes internet na adresu níže."
        }
        return "Vlastní MCP server – příkaz a argumenty nastavíš v Technických údajích."
    }

    private func serverCard(server: MCPServerConfig) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: server.isChromeDevTools ? "safari" : "server.rack")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .textSelection(.enabled)
                    Text(serverSubtitle(server))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: binding(server.id, \.enabled, default: false))
                    .labelsHidden()
                    .help(server.enabled ? "Server je zapnutý" : "Server je vypnutý")
                Text(server.enabled ? "Zapnuto" : "Vypnuto")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .leading)
                Button(role: .destructive) {
                    viewModel.removeMCPServer(id: server.id)
                } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Odebrat server")
                .accessibilityLabel("Odebrat server")
            }

            statusRow(for: server)

            labeledField(
                label: "Název serveru",
                hint: "Jméno serveru v nastavení a v názvech jeho nástrojů v chatu.",
                placeholder: "Název serveru",
                text: binding(server.id, \.name, default: "")
            )

            if !server.isChromeDevTools {
                Picker("Typ serveru", selection: binding(server.id, \.transport, default: .stdio)) {
                    Text("Na tomto počítači").tag(MCPTransport.stdio)
                    Text("Vzdálený (URL)").tag(MCPTransport.http)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 340, alignment: .leading)
                .accessibilityLabel("Typ serveru")
            }

            if server.isRemote {
                // Vzdálený server nepotřebuje příkaz – stačí adresa a token,
                // proto jsou rovnou v kartě, ne schované v Technických údajích.
                labeledField(
                    label: "Adresa serveru (URL)",
                    hint: "Adresa vzdáleného MCP serveru, např. https://example.com/mcp. Server musí podporovat přenos Streamable HTTP.",
                    placeholder: "https://…/mcp",
                    text: urlBinding(serverID: server.id)
                )
                labeledField(
                    label: "Token",
                    hint: "Token serveru – posílá se jako Bearer. Vyplň jen když ho server vyžaduje; stačí holý token bez předpony Bearer.",
                    placeholder: "token serveru",
                    secure: true,
                    text: tokenBinding(serverID: server.id)
                )
                DisclosureGroup(isExpanded: techIsExpanded(server.id)) {
                    labeledField(
                        label: "Další hlavičky",
                        hint: "Jen když server vyžaduje další HTTP hlavičky. Formát: HLAVIČKA=hodnota, oddělené čárkou.",
                        placeholder: "X-API-KLÍČ=tvoje-hodnota",
                        text: headersBinding(serverID: server.id)
                    )
                    .padding(.top, 6)
                } label: {
                    Text("Technické údaje").font(.callout)
                }
            } else {
                DisclosureGroup(isExpanded: techIsExpanded(server.id)) {
                    VStack(alignment: .leading, spacing: 10) {
                        labeledField(
                            label: "Příkaz ke spuštění",
                            hint: "Program, který server spustí – např. npx nebo python3, případně úplná cesta k programu.",
                            placeholder: "npx",
                            text: binding(server.id, \.command, default: "")
                        )
                        labeledField(
                            label: "Argumenty",
                            hint: server.isChromeDevTools
                                ? "Oddělené čárkou. Volitelně můžeš přidat --autoConnect (použije už běžící Chrome) nebo --headless (bez okna)."
                                : "Oddělené čárkou, např. -y, název-balíčku.",
                            placeholder: server.isChromeDevTools ? "-y, chrome-devtools-mcp@latest" : "-y, název-balíčku",
                            text: argsBinding(serverID: server.id)
                        )
                        labeledField(
                            label: "Další nastavení (prostředí)",
                            hint: "Jen když server vyžaduje klíče nebo jiné proměnné. Formát: KLÍČ=hodnota, oddělené čárkou.",
                            placeholder: "API_KLÍČ=tvoje-hodnota",
                            text: envBinding(serverID: server.id)
                        )
                    }
                    .padding(.top, 6)
                } label: {
                    Text("Technické údaje").font(.callout)
                }
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
    }

    /// Popisek nad polem + pole + krátká nápověda pod ním. Vždy zarovnané vlevo –
    /// žádné hodnoty plovoucí v pravém sloupci formuláře.
    private func labeledField(label: String, hint: String, placeholder: String, secure: Bool = false, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout.weight(.medium))
            Group {
                if secure {
                    SecureField(placeholder, text: text)
                } else {
                    TextField(placeholder, text: text)
                }
            }
            .textFieldStyle(.roundedBorder)
            .font(.system(.callout, design: .monospaced))
            .accessibilityLabel(label)
            Text(hint)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func statusRow(for server: MCPServerConfig) -> some View {
        let status = viewModel.mcpStatuses.first(where: { $0.name == server.name })
        if let error = status?.error, !error.isEmpty {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let tools = status?.tools, !tools.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Label("Připojeno – \(tools.count) nástrojů", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                DisclosureGroup(isExpanded: toolsIsExpanded(server.id)) {
                    Text(tools.joined(separator: ", "))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 2)
                } label: {
                    Text("Názvy nástrojů").font(.caption)
                }
            }
        } else if server.enabled {
            Text("Zatím neotestováno. Po uložení a připojení se tu objeví, jestli server běží a kolik má nástrojů.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text("Vypnutý server chat nepoužije.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func techIsExpanded(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { viewModel.expandedMCPTech.contains(id) },
            set: { value in
                if value { viewModel.expandedMCPTech.insert(id) } else { viewModel.expandedMCPTech.remove(id) }
            }
        )
    }

    private func toolsIsExpanded(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { viewModel.expandedMCPTools.contains(id) },
            set: { value in
                if value { viewModel.expandedMCPTools.insert(id) } else { viewModel.expandedMCPTools.remove(id) }
            }
        )
    }

    // Vazby podle ID serveru: server se při každém přístupu dohledá čerstvě,
    // takže aktualizace karty odebraného/přidaného serveru nesáhne mimo seznam
    // (dřívější vazba na pozici při změně seznamu způsobovala pád aplikace).
    private func binding<T>(_ serverID: UUID, _ keyPath: WritableKeyPath<MCPServerConfig, T>, default defaultValue: T) -> Binding<T> {
        Binding(
            get: {
                viewModel.mcpConfigDraft.servers.first(where: { $0.id == serverID })?[keyPath: keyPath] ?? defaultValue
            },
            set: { value in
                guard let index = viewModel.mcpConfigDraft.servers.firstIndex(where: { $0.id == serverID }) else { return }
                viewModel.mcpConfigDraft.servers[index][keyPath: keyPath] = value
            }
        )
    }

    private func argsBinding(serverID: UUID) -> Binding<String> {
        Binding(
            get: {
                viewModel.mcpConfigDraft.servers.first(where: { $0.id == serverID })?.args.joined(separator: ", ") ?? ""
            },
            set: { value in
                guard let index = viewModel.mcpConfigDraft.servers.firstIndex(where: { $0.id == serverID }) else { return }
                viewModel.mcpConfigDraft.servers[index].args = value
                    .split(separator: ",", omittingEmptySubsequences: true)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            }
        )
    }

    private func envBinding(serverID: UUID) -> Binding<String> {
        dictionaryTextBinding(serverID: serverID, keyPath: \.env)
    }

    private func headersBinding(serverID: UUID) -> Binding<String> {
        dictionaryTextBinding(serverID: serverID, keyPath: \.headers)
    }

    /// Slovník jako text „KLÍČ=hodnota, KLÍČ2=hodnota2“ – pro env i HTTP hlavičky.
    private func dictionaryTextBinding(serverID: UUID, keyPath: WritableKeyPath<MCPServerConfig, [String: String]>) -> Binding<String> {
        Binding(
            get: {
                (viewModel.mcpConfigDraft.servers.first(where: { $0.id == serverID })?[keyPath: keyPath] ?? [:])
                    .sorted { $0.key < $1.key }
                    .map { "\($0.key)=\($0.value)" }
                    .joined(separator: ", ")
            },
            set: { value in
                guard let index = viewModel.mcpConfigDraft.servers.firstIndex(where: { $0.id == serverID }) else { return }
                var dictionary: [String: String] = [:]
                for pair in value.split(separator: ",", omittingEmptySubsequences: true) {
                    let parts = pair.split(separator: "=", maxSplits: 1)
                    if parts.count == 2 {
                        dictionary[String(parts[0]).trimmingCharacters(in: .whitespaces)] =
                            String(parts[1]).trimmingCharacters(in: .whitespaces)
                    }
                }
                viewModel.mcpConfigDraft.servers[index][keyPath: keyPath] = dictionary
            }
        )
    }

    private func urlBinding(serverID: UUID) -> Binding<String> {
        optionalTextBinding(serverID: serverID, keyPath: \.url)
    }

    private func tokenBinding(serverID: UUID) -> Binding<String> {
        optionalTextBinding(serverID: serverID, keyPath: \.token)
    }

    /// Nepovinný text (URL/token): prázdná hodnota se ukládá jako nil,
    /// jinak oříznutá o mezery na koncích.
    private func optionalTextBinding(serverID: UUID, keyPath: WritableKeyPath<MCPServerConfig, String?>) -> Binding<String> {
        Binding(
            get: {
                viewModel.mcpConfigDraft.servers.first(where: { $0.id == serverID })?[keyPath: keyPath] ?? ""
            },
            set: { value in
                guard let index = viewModel.mcpConfigDraft.servers.firstIndex(where: { $0.id == serverID }) else { return }
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                viewModel.mcpConfigDraft.servers[index][keyPath: keyPath] = trimmed.isEmpty ? nil : trimmed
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
