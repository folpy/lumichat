import Foundation
import Observation
#if canImport(LumichatCore)
import LumichatCore
#endif

/// Režim schvalování nástrojů (volí se v composeru, platí globálně).
enum ApprovalMode: String, CaseIterable {
    case ask
    case files
    case all

    var label: String {
        switch self {
        case .ask: return "Ptát se"
        case .files: return "Povolit soubory a web"
        case .all: return "Povolit vše"
        }
    }
    var detail: String {
        switch self {
        case .ask: return "Ptát se před každým nástrojem"
        case .files: return "Povolit soubory a web bez ptaní (MCP nástroje se ptají dál)"
        case .all: return "Povolit vše bez ptaní"
        }
    }
}

/// Uživatelská nastavení. API klíče sem nepatří – ty žijí v Keychain (viz KeychainAPIKeyStore).
@Observable
final class AppSettings {
    var provider: ProviderKind {
        didSet { defaults.set(provider.rawValue, forKey: Keys.provider) }
    }
    var temperatureEnabled: Bool {
        didSet { defaults.set(temperatureEnabled, forKey: Keys.temperatureEnabled) }
    }
    var temperature: Double {
        didSet { defaults.set(temperature, forKey: Keys.temperature) }
    }
    /// Zvolený effort přemýšlení; nil = nechat výchozí hodnotu modelu.
    var reasoningEffort: ReasoningEffort? {
        didSet {
            if let raw = reasoningEffort?.rawValue {
                defaults.set(raw, forKey: Keys.reasoningEffort)
            } else {
                defaults.removeObject(forKey: Keys.reasoningEffort)
            }
        }
    }
    /// Oblíbené modely ve tvaru "providerRaw/modelId".
    var favoriteModels: Set<String> {
        didSet { defaults.set(Array(favoriteModels), forKey: Keys.favorites) }
    }
    /// Nástroje, které uživatel schválil natrvalo ("vždy povolit").
    var alwaysAllowedTools: Set<String> {
        didSet { defaults.set(Array(alwaysAllowedTools), forKey: Keys.alwaysAllowedTools) }
    }
    var approvalMode: ApprovalMode {
        didSet { defaults.set(approvalMode.rawValue, forKey: Keys.approvalMode) }
    }
    var agentRules: [AgentRule] {
        didSet {
            if let data = try? JSONEncoder().encode(agentRules) {
                defaults.set(data, forKey: Keys.agentRules)
            }
        }
    }
    /// Zobrazovat v chatu plné výstupy nástrojů. Výchozí false – u nástrojů jsou vidět jen stručné kroky.
    var showToolDetails: Bool {
        didSet { defaults.set(showToolDetails, forKey: Keys.showToolDetails) }
    }

    private var modelsByProvider: [ProviderKind: String]
    private let defaults: UserDefaults

    private enum Keys {
        static let provider = "settings.provider"
        static let temperatureEnabled = "settings.temperatureEnabled"
        static let temperature = "settings.temperature"
        static let reasoningEffort = "settings.reasoningEffort"
        static let favorites = "settings.favoriteModels"
        static let alwaysAllowedTools = "settings.alwaysAllowedTools"
        static let approvalMode = "settings.approvalMode"
        static let showToolDetails = "settings.showToolDetails"
        static let agentRules = "settings.agentRules"
        static let modelsByProvider = "settings.modelsByProvider"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Migrace nastavení ze staré domény (přejmenování cz.localaichat.app -> dev.lumichat.app).
        if defaults.string(forKey: Keys.provider) == nil,
           let legacy = UserDefaults(suiteName: "cz.localaichat.app") {
            for key in [Keys.provider, Keys.temperatureEnabled, Keys.temperature, Keys.favorites, Keys.alwaysAllowedTools, Keys.approvalMode, Keys.showToolDetails, Keys.agentRules, Keys.modelsByProvider] {
                if let value = legacy.object(forKey: key) {
                    defaults.set(value, forKey: key)
                }
            }
        }
        provider = ProviderKind(rawValue: defaults.string(forKey: Keys.provider) ?? "") ?? .deepSeek
        temperatureEnabled = defaults.bool(forKey: Keys.temperatureEnabled)
        temperature = defaults.object(forKey: Keys.temperature) as? Double ?? 0.7
        reasoningEffort = defaults.string(forKey: Keys.reasoningEffort).flatMap(ReasoningEffort.init(rawValue:))
        favoriteModels = Set(defaults.stringArray(forKey: Keys.favorites) ?? [])
        alwaysAllowedTools = Set(defaults.stringArray(forKey: Keys.alwaysAllowedTools) ?? [])
        approvalMode = ApprovalMode(rawValue: defaults.string(forKey: Keys.approvalMode) ?? "") ?? .ask
        showToolDetails = defaults.bool(forKey: Keys.showToolDetails)
        agentRules = defaults.data(forKey: Keys.agentRules)
            .flatMap { try? JSONDecoder().decode([AgentRule].self, from: $0) } ?? []
        if let data = defaults.data(forKey: Keys.modelsByProvider),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            modelsByProvider = Dictionary(
                uniqueKeysWithValues: decoded.compactMap { (key, value) in
                    ProviderKind(rawValue: key).map { ($0, value) }
                }
            )
        } else {
            modelsByProvider = [:]
        }
    }

    func model(for provider: ProviderKind) -> String {
        let stored = modelsByProvider[provider]?.trimmingCharacters(in: .whitespaces)
        if let stored, !stored.isEmpty { return stored }
        return provider.defaultModel
    }

    func setModel(_ model: String, for provider: ProviderKind) {
        modelsByProvider[provider] = model
        if let data = try? JSONEncoder().encode(modelsByProvider.mapKeys { $0.rawValue }) {
            defaults.set(data, forKey: Keys.modelsByProvider)
        }
    }

    func isFavorite(provider: ProviderKind, model: String) -> Bool {
        favoriteModels.contains("\(provider.rawValue)/\(model)")
    }

    func toggleFavorite(provider: ProviderKind, model: String) {
        let key = "\(provider.rawValue)/\(model)"
        if favoriteModels.contains(key) { favoriteModels.remove(key) } else { favoriteModels.insert(key) }
    }

    var effectiveTemperature: Double? { temperatureEnabled ? temperature : nil }

    /// Systémový prompt pro nové běhy: pouze zapnutá pravidla ze seznamu.
    var effectiveSystemPrompt: String {
        SystemPromptComposer.compose(base: "", rules: agentRules)
    }
}

private extension Dictionary where Key == ProviderKind {
    func mapKeys<T>(_ transform: (Key) -> T) -> [T: Value] {
        var result: [T: Value] = [:]
        for (key, value) in self { result[transform(key)] = value }
        return result
    }
}
