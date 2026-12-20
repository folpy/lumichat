import Foundation
import Observation
import AppKit
import ImageIO
import UniformTypeIdentifiers
import UserNotifications
#if canImport(LumichatCore)
import LumichatCore
#endif

struct PendingAttachment: Identifiable {
    let id = UUID()
    var originalName: String
    var mimeType: String
    var imageData: Data?    // obrázek (už zmenšený pro API)
    var textContent: String? // textový soubor přečtený do paměti
    var isImage: Bool { imageData != nil }
}

/// Zpráva napsaná během běžícího běhu – čeká ve frontě a odešle se po jeho dokončení.
struct QueuedMessage: Identifiable {
    let id = UUID()
    var text: String
    var attachments: [PendingAttachment]
}

struct PendingApproval: Identifiable {
    let id = UUID()
    let conversationID: UUID
    let call: ToolCall
}

struct PendingQuestion: Identifiable {
    let id = UUID()
    let conversationID: UUID
    var question: String
    var options: [String]
    var draft: String = ""
}

/// Náhled souboru v popup okně (klik na cestu v odpovědi nebo „Zobrazit soubor“ u výsledku nástroje).
struct FilePreview: Identifiable {
    let id = UUID()
    var url: URL
    var content: String
    var isTruncated: Bool
}

/// Stav běhu vlákna pro zobrazení v sidebaru.
enum ConversationRunStatus {
    case working
    case waiting
    case finished
}

struct MCPServerStatus: Identifiable {
    var id: String { name }
    var name: String
    var tools: [String]
    var error: String?
}

@MainActor
@Observable
final class ChatViewModel {
    // Přechodný stav UI ( bez @State – kompilovatelné i bez Xcode maker ).
    var searchText: String = ""
    var apiKeyDraft: String = ""
    var newRuleDraft: String = ""
    var apiKeySavedConfirmation: Bool = false
    var mcpConfigDraft: MCPConfigFile = MCPConfigFile.load()
    var mcpIsTesting: Bool = false
    var mcpSavedNote: Bool = false
    var expandedMCPTech: Set<UUID> = []   // rozbalené „Technické údaje“ u karet MCP serverů
    var expandedMCPTools: Set<UUID> = []  // rozbalené názvy nástrojů u karet MCP serverů

    var settings: AppSettings
    var conversations: [Conversation] = []
    var selectedID: UUID?
    var draft: String = ""
    var composerTextWidth: CGFloat = 0
    var composerAttachments: [PendingAttachment] = []
    // Rozepsané zprávy a přílohy se drží zvlášť pro každé vlákno (obnoví se při přepnutí zpět).
    var draftsByConversation: [UUID: String] = [:]
    var attachmentsByConversation: [UUID: [PendingAttachment]] = [:]
    var isDropTargeted: Bool = false
    var showChatModelPicker: Bool = false
    var showSettingsModelPicker: Bool = false
    var modelPickerSearch: String = ""
    var modelPickerProvider: ProviderKind = .deepSeek
    var renamingConversationID: UUID?
    var renameDraft: String = ""
    var showRenameDialog: Bool = false
    var sidebarShowsArchive: Bool = false
    var selectedSettingsSection: SettingsSection = .provider
    var hoveredConversationID: UUID?
    private var generatingTitleIDs: Set<UUID> = []
    var chatIsNearBottom: Bool = true
    var chatIsNearTop: Bool = true
    var chatTopMinY: CGFloat = 0
    var chatContentHeight: CGFloat = 0
    var chatViewportHeight: CGFloat = 0
    // Běhy tečou nezávisle per konverzace – každé vlákno má svůj task, chyby i čekající karty.
    var activeStreamingConversationIDs: Set<UUID> = []
    var errorMessages: [UUID: String] = [:]
    /// Vlákna, jejichž poslední běh spadl na chybě poskytovatele – u nich banner
    /// nabídne tlačítko „Zkusit znovu“, které běh zopakuje z uložené historie.
    var retryableErrorConversationIDs: Set<UUID> = []
    /// Varování, že se MCP server nespustil – odděleně od errorMessages, aby nezablokovalo
    /// odeslání další zprávy z fronty po dokončení běhu (to fronta pozná podle errorMessages).
    var mcpWarnings: [UUID: String] = [:]
    var pendingApprovals: [UUID: PendingApproval] = [:]
    var pendingQuestions: [UUID: PendingQuestion] = [:]
    var queuedMessages: [UUID: [QueuedMessage]] = [:]
    var filePreview: FilePreview?
    var copiedCode: String?
    private var copiedCodeToken: UUID?
    var finishedConversationIDs: Set<UUID> = []
    private(set) var mcpStatuses: [MCPServerStatus] = []
    var mcpToolCount: Int {
        mcpStatuses.reduce(0) { $0 + $1.tools.count }
    }

    /// Modely poskytovatelů s dynamickým seznamem (OpenRouter, OpenCode Go) cachované na disku.
    private(set) var dynamicModelsCache: [ProviderKind: [AIModel]] = [:]
    private var loadingModelProviders: Set<ProviderKind> = []
    var isLoadingModels: Bool { !loadingModelProviders.isEmpty }

    private let keyStore: any APIKeyStoring
    private let store: any ConversationStoring
    private let providerClient = OpenAICompatibleProvider()
    private let attachmentStore = AttachmentStore()
    let fileToolExecutor = FileToolExecutor()
    let webFetchToolExecutor = WebFetchToolExecutor()
    let webInspectToolExecutor = WebInspectToolExecutor()

    var totalToolCount: Int {
        FileToolExecutor.toolCount + QuestionToolExecutor.toolCount
            + WebFetchToolExecutor.toolCount + 1 + mcpToolCount
    }
    private var streamTasks: [UUID: Task<Void, Never>] = [:]
    private var activeRunTokens: [UUID: UUID] = [:]
    private var approvalContinuations: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var questionContinuations: [UUID: CheckedContinuation<String?, Never>] = [:]
    private var mcpRegistry: MCPToolRegistry?
    private let modelsCacheDirectory: URL

    init(
        settings: AppSettings = AppSettings(),
        keyStore: (any APIKeyStoring)? = nil,
        store: (any ConversationStoring)? = nil
    ) {
        self.settings = settings
        self.keyStore = keyStore ?? KeychainAPIKeyStore()
        self.store = store ?? JSONConversationStore()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        modelsCacheDirectory = support.appendingPathComponent("Lumichat")

        conversations = self.store.loadAll()
        // Prázdné placeholdery z běhu, který aplikace nestihla při ukončení uklidit,
        // jinak v historii zůstávají jako „duchové“ (a při dalším běhu se tváří jako načítání).
        for i in conversations.indices {
            conversations[i].messages.removeAll(where: Self.isEmptyPlaceholder)
        }
        loadModelsCache()
        if settings.provider.hasDynamicModels && !hasCachedModels(for: settings.provider) {
            let provider = settings.provider
            Task { self.loadModels(for: provider) }
        }
        if conversations.isEmpty {
            let conversation = makeConversation()
            conversations = [conversation]
            selectedID = conversation.id
        } else {
            selectedID = conversations.first(where: { $0.archivedAt == nil })?.id
        }
        save()
        reloadMCP(connect: false)
    }

    /// Prázdná zpráva asistenta bez obsahu, přemýšlení i volání nástrojů = nedokončený placeholder běhu.
    static func isEmptyPlaceholder(_ message: StoredMessage) -> Bool {
        message.role == .assistant
            && message.content.isEmpty
            && (message.reasoning?.isEmpty ?? true)
            && (message.toolCalls?.isEmpty ?? true)
    }

    // MARK: - Aktuální konverzace

    var selectedConversation: Conversation? {
        conversations.first { $0.id == selectedID }
    }

    var sortedConversations: [Conversation] {
        activeConversations
    }

    var activeConversations: [Conversation] {
        conversations
            .filter { $0.archivedAt == nil }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    var archivedConversations: [Conversation] {
        conversations
            .filter { $0.archivedAt != nil }
            .sorted { ($0.archivedAt ?? .distantPast) > ($1.archivedAt ?? .distantPast) }
    }

    func models(for provider: ProviderKind) -> [AIModel] {
        switch provider {
        case .deepSeek:
            return provider.staticModels
        case .openRouter, .openCodeGo:
            let current = settings.model(for: provider)
            var models = dynamicModelsCache[provider] ?? []
            if !models.contains(where: { $0.id == current }) {
                models.insert(AIModel(id: current), at: 0)
            }
            return models
        }
    }

    func recomputeNearBottom() {
        let maxOffset = max(0, chatContentHeight - chatViewportHeight)
        let nearBottom = (-chatTopMinY) >= maxOffset - 140
        if nearBottom != chatIsNearBottom { chatIsNearBottom = nearBottom }
        let nearTop = (-chatTopMinY) <= 140
        if nearTop != chatIsNearTop { chatIsNearTop = nearTop }
    }

    func recentModels(for provider: ProviderKind) -> [AIModel] {
        var seen: Set<String> = []
        var result: [AIModel] = []
        for conversation in sortedConversations where conversation.provider == provider {
            let id = conversation.model
            guard !id.isEmpty, !seen.contains(id) else { continue }
            seen.insert(id)
            let known = models(for: provider).first { $0.id == id } ?? AIModel(id: id)
            result.append(known)
            if result.count >= 6 { break }
        }
        return result
    }

    func favoriteModels(for provider: ProviderKind) -> [AIModel] {
        let ids = settings.favoriteModels.compactMap { entry -> String? in
            let prefix = "\(provider.rawValue)/"
            guard entry.hasPrefix(prefix) else { return nil }
            return String(entry.dropFirst(prefix.count))
        }
        let all = models(for: provider)
        return ids.compactMap { id in all.first(where: { $0.id == id }) ?? AIModel(id: id) }
    }

    // MARK: - Konverzace CRUD

    private func makeConversation() -> Conversation {
        Conversation(
            provider: settings.provider,
            model: settings.model(for: settings.provider)
        )
    }

    /// Přepnutí výběru vždy ukládá rozepsanou zprávu/přílohy starého vlákna a obnoví
    /// to, co patří do nového – draft nikdy nepřeteče do jiné konverzace.
    private func switchSelectedConversation(to newID: UUID?) {
        if let oldID = selectedID {
            draftsByConversation[oldID] = draft
            attachmentsByConversation[oldID] = composerAttachments
        }
        selectedID = newID
        draft = newID.flatMap { draftsByConversation[$0] } ?? ""
        composerAttachments = newID.flatMap { attachmentsByConversation[$0] } ?? []
    }

    func createConversation() {
        let conversation = makeConversation()
        conversations.insert(conversation, at: 0)
        switchSelectedConversation(to: conversation.id)
        save()
    }

    func archiveConversation(id: UUID) {
        stopStreaming(conversationID: id)
        queuedMessages[id] = nil
        finishedConversationIDs.remove(id)
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].archivedAt = Date()
        conversations[index].touch()
        if selectedID == id {
            switchSelectedConversation(to: activeConversations.first?.id)
        }
        save()
    }

    func unarchiveConversation(id: UUID) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].archivedAt = nil
        conversations[index].touch()
        save()
        sidebarShowsArchive = false
        switchSelectedConversation(to: id)
    }

    func deleteConversation(id: UUID) {
        stopStreaming(conversationID: id)
        queuedMessages[id] = nil
        finishedConversationIDs.remove(id)
        errorMessages[id] = nil
        retryableErrorConversationIDs.remove(id)
        conversations.removeAll { $0.id == id }
        if selectedID == id {
            switchSelectedConversation(to: conversations.first?.id)
        }
        draftsByConversation[id] = nil
        attachmentsByConversation[id] = nil
        save()
    }

    func selectConversation(id: UUID) {
        guard selectedID != id else { return }
        // Přepnutí vlákna běhy nezastavuje – pokračují na pozadí dál.
        switchSelectedConversation(to: id)
        finishedConversationIDs.remove(id)
    }

    func isStreaming(_ conversationID: UUID) -> Bool {
        activeStreamingConversationIDs.contains(conversationID)
    }

    func errorMessage(for conversationID: UUID) -> String? {
        errorMessages[conversationID]
    }

    func clearError(for conversationID: UUID) {
        errorMessages[conversationID] = nil
        retryableErrorConversationIDs.remove(conversationID)
    }

    func canRetryLastRequest(for conversationID: UUID) -> Bool {
        retryableErrorConversationIDs.contains(conversationID)
            && errorMessages[conversationID] != nil
            && !activeStreamingConversationIDs.contains(conversationID)
    }

    /// Zopakuje poslední selhaný běh z historie vlákna – nová uživatelská zpráva
    /// se nepřidává a už provedené kroky nástrojů se neopakují, model naváže
    /// na posledním stavu (popř. jen na dotazu, pokud selhal hned první požadavek).
    func retryLastRequest(for conversationID: UUID) {
        guard canRetryLastRequest(for: conversationID),
              let index = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        let provider = conversations[index].provider
        let model = conversations[index].model
        guard let apiKey = apiKey(for: provider), !apiKey.isEmpty else {
            errorMessages[conversationID] = ProviderError.missingAPIKey(provider).localizedDescription
            retryableErrorConversationIDs.remove(conversationID)
            openSettings()
            return
        }
        retryableErrorConversationIDs.remove(conversationID)
        errorMessages[conversationID] = nil
        mcpWarnings[conversationID] = nil
        conversations[index].messages.removeAll(where: Self.isEmptyPlaceholder)
        // Případná nedokončená odpověď asistenta z přerušeného streamu není
        // dokončená zpráva – při opakování ji zahodíme, ať ji model nebere
        // jako hotovou odpověď. Zprávy s voláním nástrojů (a jejich výsledky) zůstávají.
        while let last = conversations[index].messages.last,
              last.role == .assistant,
              last.toolCalls?.isEmpty != false {
            conversations[index].messages.removeLast()
        }
        conversations[index].touch()
        save()
        launchRun(conversationID: conversationID, provider: provider, model: model, apiKey: apiKey)
    }

    func clearMCPWarning(for conversationID: UUID) {
        mcpWarnings[conversationID] = nil
    }

    /// Chyba pro právě otevřené vlákno (přílohy, schránka, export, načtení modelů…).
    private func setCurrentError(_ message: String?) {
        guard let selectedID else { return }
        errorMessages[selectedID] = message
    }

    func pendingApproval(for conversationID: UUID) -> PendingApproval? {
        pendingApprovals[conversationID]
    }

    func pendingQuestion(for conversationID: UUID) -> PendingQuestion? {
        pendingQuestions[conversationID]
    }

    /// Stav vlákna pro sidebar: pracuje / čeká na uživatele (schválení nebo odpověď) / právě dokončeno.
    func runStatus(for conversation: Conversation) -> ConversationRunStatus? {
        if activeStreamingConversationIDs.contains(conversation.id) {
            return (pendingApprovals[conversation.id] != nil || pendingQuestions[conversation.id] != nil) ? .waiting : .working
        }
        if finishedConversationIDs.contains(conversation.id) { return .finished }
        return nil
    }

    func switchProvider(_ provider: ProviderKind) {
        settings.provider = provider
        guard let index = conversations.firstIndex(where: { $0.id == selectedID }) else { return }
        conversations[index].provider = provider
        conversations[index].model = settings.model(for: provider)
        conversations[index].touch()
        save()
        loadModelsIfNeeded(for: provider)
    }

    func setModel(_ model: String) {
        guard let index = conversations.firstIndex(where: { $0.id == selectedID }) else { return }
        let provider = conversations[index].provider
        settings.setModel(model, for: provider)
        conversations[index].model = model
        conversations[index].touch()
        save()
    }

    /// Úrovně effortu, které model podle metadat poskytovatele podporuje.
    func supportedReasoningEfforts(for provider: ProviderKind, model: String) -> [ReasoningEffort] {
        models(for: provider).first(where: { $0.id == model })?.reasoningEfforts ?? []
    }

    /// Efektivní effort pro běh: uložená volba jen pokud ji zvolený model podporuje.
    func effectiveReasoningEffort(for provider: ProviderKind, model: String) -> ReasoningEffort? {
        guard let selected = settings.reasoningEffort,
              supportedReasoningEfforts(for: provider, model: model).contains(selected) else { return nil }
        return selected
    }

    func setReasoningEffort(_ effort: ReasoningEffort?) {
        settings.reasoningEffort = effort
    }

    // MARK: - API klíče / modely

    func apiKey(for provider: ProviderKind) -> String? {
        keyStore.apiKey(for: provider)
    }

    func saveAPIKey(_ key: String, for provider: ProviderKind) {
        try? keyStore.setApiKey(key, for: provider)
        if provider.hasDynamicModels {
            loadModels(for: provider)
        }
    }

    func deleteAPIKey(for provider: ProviderKind) {
        try? keyStore.setApiKey(nil, for: provider)
    }

    func hasCachedModels(for provider: ProviderKind) -> Bool {
        !(dynamicModelsCache[provider] ?? []).isEmpty
    }

    func loadModelsIfNeeded(for provider: ProviderKind) {
        guard provider.hasDynamicModels, !hasCachedModels(for: provider) else { return }
        loadModels(for: provider)
    }

    func isLoadingModels(for provider: ProviderKind) -> Bool {
        loadingModelProviders.contains(provider)
    }

    private func modelsCacheURL(for provider: ProviderKind) -> URL {
        // v2: starší cache neobsahovaly podporované efforty modelů.
        let fileName = provider == .openRouter ? "openrouter-models-v2.json" : "\(provider.rawValue)-models-v2.json"
        return modelsCacheDirectory.appendingPathComponent(fileName)
    }

    private func loadModelsCache() {
        for provider in ProviderKind.allCases where provider.hasDynamicModels {
            guard let data = try? Data(contentsOf: modelsCacheURL(for: provider)),
                  let decoded = try? JSONDecoder().decode([AIModel].self, from: data) else { continue }
            dynamicModelsCache[provider] = decoded
        }
    }

    private func saveModelsCache(for provider: ProviderKind) {
        try? FileManager.default.createDirectory(at: modelsCacheDirectory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(dynamicModelsCache[provider] ?? []) {
            try? data.write(to: modelsCacheURL(for: provider), options: [.atomic])
        }
    }

    func loadModels(for provider: ProviderKind) {
        guard provider.hasDynamicModels, !loadingModelProviders.contains(provider) else { return }
        loadingModelProviders.insert(provider)
        Task {
            defer { loadingModelProviders.remove(provider) }
            do {
                let models = try await providerClient.fetchModels(
                    provider: provider,
                    apiKey: apiKey(for: provider)
                )
                dynamicModelsCache[provider] = models.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                saveModelsCache(for: provider)
            } catch {
                if !hasCachedModels(for: provider) {
                    setCurrentError(error.localizedDescription)
                }
            }
        }
    }

    // MARK: - MCP

    func reloadMCP(connect: Bool = true) {
        let config = MCPConfigFile.load()
        let oldRegistry = mcpRegistry
        mcpRegistry = config.servers.contains { $0.enabled } ? MCPToolRegistry(configs: config.servers) : nil
        mcpStatuses = config.servers.map { MCPServerStatus(name: $0.name, tools: [], error: nil) }
        Task {
            if let oldRegistry { await oldRegistry.stopAll() }
            if connect { await self.testMCP() }
        }
    }

    func testMCP() async {
        guard let registry = mcpRegistry else {
            mcpStatuses = MCPConfigFile.load().servers.map { MCPServerStatus(name: $0.name, tools: [], error: $0.enabled ? nil : "Vypnuto") }
            return
        }
        let results = await registry.startAll()
        mcpStatuses = results.map { MCPServerStatus(name: $0.server, tools: $0.tools.map(\.name), error: $0.error) }
    }

    func addChromeDevToolsMCP() {
        guard !mcpConfigDraft.servers.contains(where: \.isChromeDevTools) else { return }
        mcpConfigDraft.chromeDevToolsRemoved = false
        mcpConfigDraft.servers.append(.chromeDevTools)
    }

    func addCustomMCPServer() {
        let name = MCPConfigFile.uniqueServerName(
            base: "nový-server",
            existingNames: mcpConfigDraft.servers.map(\.name)
        )
        mcpConfigDraft.servers.append(MCPServerConfig(
            name: name,
            command: "npx",
            args: ["-y", "package-name"],
            enabled: false
        ))
    }

    /// Vzdálený server: žádný příkaz, jen URL + token vyplní uživatel přímo
    /// v kartě – proto ji rovnou rozbalíme.
    func addRemoteMCPServer() {
        let name = MCPConfigFile.uniqueServerName(
            base: "vzdálený-server",
            existingNames: mcpConfigDraft.servers.map(\.name)
        )
        let server = MCPServerConfig(
            name: name,
            transport: .http,
            enabled: false
        )
        mcpConfigDraft.servers.append(server)
        expandedMCPTech.insert(server.id)
    }

    /// Odebrání podle ID (ne pozice) – karty v Nastavení jsou na ID vázané,
    /// odebrání jiného serveru nesmí posunout vazby ostatních karet.
    func removeMCPServer(id: UUID) {
        guard let index = mcpConfigDraft.servers.firstIndex(where: { $0.id == id }) else { return }
        if mcpConfigDraft.servers[index].isChromeDevTools {
            mcpConfigDraft.chromeDevToolsRemoved = true
        }
        mcpConfigDraft.servers.remove(at: index)
        expandedMCPTech.remove(id)
        expandedMCPTools.remove(id)
    }

    // MARK: - Odeslání zprávy

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasComposerContent = !text.isEmpty || !composerAttachments.isEmpty
        guard let conversationID = selectedID,
              conversations.contains(where: { $0.id == conversationID }) else { return }

        // Běh právě běží -> zpráva jde do fronty a odešle se sama po jeho dokončení.
        if activeStreamingConversationIDs.contains(conversationID) {
            guard hasComposerContent else { return }
            queuedMessages[conversationID, default: []].append(
                QueuedMessage(text: text, attachments: composerAttachments)
            )
            draft = ""
            composerAttachments = []
            return
        }

        if hasComposerContent {
            if beginRun(conversationID: conversationID, text: text, attachments: composerAttachments) {
                draft = ""
                composerAttachments = []
            }
            return
        }

        // Prázdný composer, ale ve frontě něco čeká (např. po zastavení předchozího běhu).
        if let next = popQueuedMessage(conversationID: conversationID),
           !beginRun(conversationID: conversationID, text: next.text, attachments: next.attachments) {
            queuedMessages[conversationID, default: []].insert(next, at: 0)
        }
    }

    private func popQueuedMessage(conversationID: UUID) -> QueuedMessage? {
        guard var queue = queuedMessages[conversationID], !queue.isEmpty else { return nil }
        let first = queue.removeFirst()
        queuedMessages[conversationID] = queue.isEmpty ? nil : queue
        return first
    }

    func removeQueuedMessage(conversationID: UUID, id: UUID) {
        queuedMessages[conversationID]?.removeAll { $0.id == id }
        if queuedMessages[conversationID]?.isEmpty == true {
            queuedMessages[conversationID] = nil
        }
    }

    @discardableResult
    private func beginRun(conversationID: UUID, text: String, attachments: [PendingAttachment]) -> Bool {
        guard let index = conversations.firstIndex(where: { $0.id == conversationID }),
              !activeStreamingConversationIDs.contains(conversationID) else { return false }
        let provider = conversations[index].provider
        let model = conversations[index].model

        // DeepSeek chat model obrázky nepřijímá – rovnou to řekni, ať nevznikne chyba až na serveru.
        if provider == .deepSeek, attachments.contains(where: { $0.isImage }) {
            errorMessages[conversationID] = "DeepSeek zatím nepřijímá obrázky. Přepni na model, který obrázky umí (např. na OpenRouteru nebo OpenCode Go), nebo obrázek odeber (křížek na miniaturce)."
            return false
        }

        guard let apiKey = apiKey(for: provider), !apiKey.isEmpty else {
            errorMessages[conversationID] = ProviderError.missingAPIKey(provider).localizedDescription
            openSettings()
            return false
        }

        // Přílohy: obrázky uložíme na disk, textové soubory přilepíme do obsahu zprávy.
        var fullText = text
        var storedAttachments: [StoredAttachment] = []
        for attachment in attachments {
            if let data = attachment.imageData {
                let ext = attachment.mimeType == "image/jpeg" ? "jpg" : attachment.mimeType == "image/png" ? "png" : "img"
                if let relative = try? attachmentStore.save(data: data, extension: ext) {
                    storedAttachments.append(StoredAttachment(
                        originalName: attachment.originalName,
                        mimeType: attachment.mimeType,
                        storedFileName: relative
                    ))
                }
            } else if let attachmentText = attachment.textContent {
                storedAttachments.append(StoredAttachment(
                    originalName: attachment.originalName,
                    mimeType: attachment.mimeType,
                    storedFileName: nil
                ))
                fullText += "\n\n--- Příloha: \(attachment.originalName) ---\n\(attachmentText)"
            }
        }
        errorMessages[conversationID] = nil
        retryableErrorConversationIDs.remove(conversationID)
        mcpWarnings[conversationID] = nil
        conversations[index].messages.removeAll(where: Self.isEmptyPlaceholder)
        conversations[index].messages.append(StoredMessage(
            role: .user,
            content: fullText,
            attachments: storedAttachments.isEmpty ? nil : storedAttachments
        ))
        if conversations[index].messages.count == 1 {
            let titleSource = text.isEmpty ? (storedAttachments.first?.originalName ?? "Nová konverzace") : text
            conversations[index].title = String(titleSource.prefix(60))
        }
        conversations[index].touch()
        save()
        return launchRun(conversationID: conversationID, provider: provider, model: model, apiKey: apiKey)
    }

    /// Spustí běh modelu nad aktuální historií vlákna (bez přidávání nové zprávy) –
    /// používá jak odeslání zprávy, tak opakování selhaného běhu.
    @discardableResult
    private func launchRun(conversationID: UUID, provider: ProviderKind, model: String, apiKey: String) -> Bool {
        guard let index = conversations.firstIndex(where: { $0.id == conversationID }),
              !activeStreamingConversationIDs.contains(conversationID) else { return false }
        let apiMessages = buildAPIMessages(conversation: conversations[index])
        let placeholderID = UUID()
        conversations[index].messages.append(StoredMessage(id: placeholderID, role: .assistant, content: ""))
        activeStreamingConversationIDs.insert(conversationID)
        let runToken = UUID()
        activeRunTokens[conversationID] = runToken
        finishedConversationIDs.remove(conversationID)

        let streamer = providerClient
        let questionExecutor = QuestionToolExecutor { [weak self] request in
            guard let self else { return nil }
            return await self.requestQuestion(request, conversationID: conversationID)
        }
        var toolExecutors: [any ToolExecuting] = [fileToolExecutor, questionExecutor, webFetchToolExecutor, webInspectToolExecutor]
        if let mcpRegistry {
            toolExecutors.append(mcpRegistry)
            // První běh MCP servery teprve spustí – po připojení rovnou obnov stav v Nastavení,
            // ať případná chyba připojení není schovaná (model by jinak jen řekl, že nástroje nemá).
            // Když server nenaběhl, chybu ukaž i přímo v chatu – dřív byla vidět jen v Nastavení
            // a model mezitím tvrdil, že na běžící aplikaci nemá přístup.
            Task { [weak self] in
                guard let self else { return }
                await self.testMCP()
                let failed = self.mcpStatuses.filter { $0.error != nil && $0.tools.isEmpty }
                if let first = failed.first {
                    self.mcpWarnings[conversationID] = "MCP server „\(first.name)“ se nespustil: \(first.error ?? "") Zkus Nastavení → MCP nástroje → Testovat připojení, nebo napiš znovu – aplikace zkusí připojení sama zopakovat."
                }
            }
        }
        let tools: (any ToolExecuting)? = CompositeToolExecutor(executors: toolExecutors)
        let engine = ChatEngine(
            streamer: streamer,
            tools: tools,
            approval: { [weak self] call in
                guard let self else { return false }
                return await self.requestApproval(call, conversationID: conversationID)
            }
        )
        let temperature = settings.effectiveTemperature
        let reasoningEffort = effectiveReasoningEffort(for: provider, model: model)

        let task = Task { [weak self] in
            guard let self else { return }
            var currentPlaceholderID = placeholderID
            var pendingContent = ""
            var pendingReasoning = ""
            var lastFlush = Date.distantPast

            @MainActor func flush(force: Bool = false) {
                let now = Date()
                guard force || now.timeIntervalSince(lastFlush) >= 0.05 else { return }
                lastFlush = now
                guard let convIndex = self.conversations.firstIndex(where: { $0.id == conversationID }),
                      let msgIndex = self.conversations[convIndex].messages.firstIndex(where: { $0.id == currentPlaceholderID }) else { return }
                if !pendingContent.isEmpty {
                    self.conversations[convIndex].messages[msgIndex].content += pendingContent
                    pendingContent = ""
                }
                if !pendingReasoning.isEmpty {
                    let existing = self.conversations[convIndex].messages[msgIndex].reasoning ?? ""
                    self.conversations[convIndex].messages[msgIndex].reasoning = existing + pendingReasoning
                    pendingReasoning = ""
                }
            }

            do {
                for try await event in engine.run(
                    messages: apiMessages,
                    provider: provider,
                    model: model,
                    apiKey: apiKey,
                    temperature: temperature,
                    reasoningEffort: reasoningEffort,
                    sessionID: conversationID.uuidString
                ) {
                    if Task.isCancelled { break }
                    switch event {
                    case .contentDelta(let delta):
                        pendingContent += delta
                        flush()
                    case .reasoningDelta(let delta):
                        pendingReasoning += delta
                        flush()
                    case .assistantMessage(let content, let reasoning, let toolCalls):
                        flush(force: true)
                        guard let convIndex = self.conversations.firstIndex(where: { $0.id == conversationID }),
                              let msgIndex = self.conversations[convIndex].messages.firstIndex(where: { $0.id == currentPlaceholderID }) else { continue }
                        // Assembler v enginu je autoritativní – přepiš nashromáždění na finální hodnoty.
                        self.conversations[convIndex].messages[msgIndex].content = content
                        self.conversations[convIndex].messages[msgIndex].reasoning = reasoning.isEmpty ? nil : reasoning
                        self.conversations[convIndex].messages[msgIndex].toolCalls = toolCalls.isEmpty ? nil : toolCalls
                        if !toolCalls.isEmpty {
                            // Další kolo tool loopu píše do nové zprávy.
                            let nextID = UUID()
                            self.conversations[convIndex].messages.append(StoredMessage(id: nextID, role: .assistant, content: ""))
                            currentPlaceholderID = nextID
                        }
                        self.conversations[convIndex].touch()
                        self.save()
                    case .toolExecuted(let call, let result):
                        flush(force: true)
                        // Obrázky z nástroje (např. screenshot z Chrome MCP) uložíme jako přílohy
                        // zprávy s výsledkem – v historii zůstanou viditelné a model je při dalším
                        // běhu dostane znovu jako obrázky, ne aby je musel znovu získávat.
                        var storedAttachments: [StoredAttachment] = []
                        for image in result.images {
                            guard let data = Data(base64Encoded: image.base64, options: [.ignoreUnknownCharacters]) else { continue }
                            let ext = image.mimeType == "image/jpeg" ? "jpg" : image.mimeType == "image/webp" ? "webp" : "png"
                            if let relative = try? self.attachmentStore.save(data: data, extension: ext) {
                                storedAttachments.append(StoredAttachment(
                                    originalName: "screenshot z nástroje \(call.name).\(ext)",
                                    mimeType: image.mimeType,
                                    storedFileName: relative
                                ))
                            }
                        }
                        self.insertToolMessage(
                            StoredMessage(
                                role: .tool,
                                content: result.text,
                                toolCallId: call.id,
                                attachments: storedAttachments.isEmpty ? nil : storedAttachments
                            ),
                            conversationID: conversationID
                        )
                    case .toolDenied(let call):
                        flush(force: true)
                        self.insertToolMessage(
                            StoredMessage(
                                role: .tool,
                                content: "Uživatel zamítl volání nástroje \(call.name).",
                                toolCallId: call.id
                            ),
                            conversationID: conversationID
                        )
                    case .finished:
                        break
                    }
                }
                flush(force: true)
            } catch {
                flush(force: true)
                if !Task.isCancelled {
                    self.errorMessages[conversationID] = error.localizedDescription
                    self.retryableErrorConversationIDs.insert(conversationID)
                }
            }

            // Prázdný placeholder po chybě/zrušení zahodíme, ať v historii nezůstává duch.
            if let convIndex = self.conversations.firstIndex(where: { $0.id == conversationID }),
               let msgIndex = self.conversations[convIndex].messages.firstIndex(where: { $0.id == currentPlaceholderID }) {
                let message = self.conversations[convIndex].messages[msgIndex]
                if message.content.isEmpty && (message.reasoning?.isEmpty ?? true) && message.toolCalls?.isEmpty != false {
                    self.conversations[convIndex].messages.remove(at: msgIndex)
                }
                self.conversations[convIndex].touch()
            }
            self.save()
            // Ukončení registrujeme jen pokud je to pořád tentýž běh (uživatel mohl
            // mezitím zastavit a v témže vlákně poslat zprávu znovu).
            if self.activeRunTokens[conversationID] == runToken {
                self.activeRunTokens[conversationID] = nil
                self.activeStreamingConversationIDs.remove(conversationID)
                self.streamTasks[conversationID] = nil
            }
            if self.errorMessages[conversationID] == nil, !Task.isCancelled {
                self.finishedConversationIDs.insert(conversationID)
                let finishedTitle = self.conversations.first(where: { $0.id == conversationID })?.title ?? "konverzace"
                self.notifyConversationFinished(title: finishedTitle)
                self.maybeGenerateTitle(conversationID: conversationID)
                // Další zpráva z fronty se odešle sama hned po dokončení tohoto běhu.
                if let next = self.popQueuedMessage(conversationID: conversationID),
                   !self.beginRun(conversationID: conversationID, text: next.text, attachments: next.attachments) {
                    self.queuedMessages[conversationID, default: []].insert(next, at: 0)
                }
            }
        }
        streamTasks[conversationID] = task
        return true
    }

    func stopStreaming(conversationID: UUID) {
        guard activeStreamingConversationIDs.contains(conversationID) else { return }
        resolveApproval(allow: false, always: false, conversationID: conversationID)
        resolveQuestion(answer: nil, conversationID: conversationID)
        streamTasks[conversationID]?.cancel()
        activeStreamingConversationIDs.remove(conversationID)
    }

    private func buildAPIMessages(conversation: Conversation) -> [APIMessage] {
        var messages: [APIMessage] = []
        // Vestavěné možnosti (web/fetch/inspect) patří do systémového promptu vždy –
        // bez této věty by model tvrdil, že na běžící aplikaci nemá přístup, i když nástroje má.
        let systemPrompt = ([AgentCapabilities.systemPrompt, settings.effectiveSystemPrompt]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n"))
        if !systemPrompt.isEmpty {
            messages.append(APIMessage(role: .system, content: systemPrompt))
        }
        for stored in ToolSequenceNormalizer.normalized(conversation.messages) {
            let images = (stored.attachments ?? []).compactMap { attachment -> APIImageAttachment? in
                guard attachment.mimeType.hasPrefix("image/"),
                      let data = attachmentStore.data(for: attachment) else { return nil }
                return APIImageAttachment(mimeType: attachment.mimeType, base64: data.base64EncodedString())
            }
            messages.append(APIMessage(stored: stored, imageAttachments: images))
        }
        return messages
    }

    /// Výsledek nástroje patří hned za zprávu asistenta s jeho voláním –
    /// ne na konec seznamu (tam už mezitím vznikl placeholder dalšího kola).
    /// Jinak poskytovatelé další požadavek odmítnou s HTTP 400.
    private func insertToolMessage(_ message: StoredMessage, conversationID: UUID) {
        guard let convIndex = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        var insertIndex = conversations[convIndex].messages.count
        if let callId = message.toolCallId,
           let assistantIndex = conversations[convIndex].messages.firstIndex(where: { $0.toolCalls?.contains(where: { $0.id == callId }) == true }) {
            insertIndex = assistantIndex + 1
            while insertIndex < conversations[convIndex].messages.count,
                  conversations[convIndex].messages[insertIndex].role == .tool {
                insertIndex += 1
            }
        }
        conversations[convIndex].messages.insert(message, at: insertIndex)
        conversations[convIndex].touch()
        save()
    }

    // MARK: - Přílohy

    func attachmentData(for attachment: StoredAttachment) -> Data? {
        attachmentStore.data(for: attachment)
    }

    /// Uloží přílohu (obrázek) jako soubor – výchozí složka je Stažené.
    func saveAttachmentImage(_ attachment: StoredAttachment) {
        guard let data = attachmentStore.data(for: attachment) else {
            setCurrentError("Obrázek se nepodařilo načíst.")
            return
        }
        let panel = NSSavePanel()
        if let type = UTType(mimeType: attachment.mimeType)
            ?? UTType(filenameExtension: (attachment.originalName as NSString).pathExtension) {
            panel.allowedContentTypes = [type]
        }
        panel.nameFieldStringValue = attachment.originalName
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.title = "Uložit obrázek"
        panel.prompt = "Uložit"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: [.atomic])
                setCurrentError(nil)
            } catch {
                setCurrentError("Obrázek se nepodařilo uložit: \(error.localizedDescription)")
            }
        }
    }

    // Miniatury příloh v zobrazované velikosti + cache: plné bitmapy z NSImage(data:)
    // (screenshoty až 2048 px ≈ 12 MB dekódovaného obrázku na kus) držely v paměti zbytečně
    // moc a data se navíc četla z disku při každém překreslení zprávy. Cache má limit
    // a systém ji při nedostatku paměti sám vyprázdní.
    private let thumbnailCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 256
        return cache
    }()

    func attachmentThumbnail(for attachment: StoredAttachment, maxPixelSize: CGFloat) -> NSImage? {
        thumbnail(forKey: "\(attachment.id.uuidString)-\(Int(maxPixelSize))",
                  maxPixelSize: maxPixelSize) {
            attachmentStore.data(for: attachment)
        }
    }

    func pendingAttachmentThumbnail(for attachment: PendingAttachment, maxPixelSize: CGFloat) -> NSImage? {
        thumbnail(forKey: "pending-\(attachment.id.uuidString)-\(Int(maxPixelSize))",
                  maxPixelSize: maxPixelSize) {
            attachment.imageData
        }
    }

    private func thumbnail(forKey key: String, maxPixelSize: CGFloat, loadData: () -> Data?) -> NSImage? {
        let cacheKey = key as NSString
        if let cached = thumbnailCache.object(forKey: cacheKey) { return cached }
        guard let data = loadData(),
              let image = Self.downsampledImage(data: data, maxPixelSize: maxPixelSize) else { return nil }
        let cost = Int(image.size.width * image.size.height * 4)
        thumbnailCache.setObject(image, forKey: cacheKey, cost: cost)
        return image
    }

    /// Zmenší obrázek rovnou při dekódování na nejvýš maxPixelSize – plná bitmapa nikdy nevznikne.
    nonisolated static func downsampledImage(data: Data, maxPixelSize: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: Int(maxPixelSize),
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else {
            return NSImage(data: data)
        }
        return NSImage(cgImage: thumb, size: NSSize(width: thumb.width, height: thumb.height))
    }

    func removeComposerAttachment(id: UUID) {
        composerAttachments.removeAll { $0.id == id }
    }

    /// Přidá obrázek (ze schránky, screenshotu nebo souboru). Velké obrázky se zmenší pro API.
    func addImageData(_ data: Data, originalName: String = "obrázek.png") {
        let prepared = Self.preparedImageData(data)
        composerAttachments.append(PendingAttachment(
            originalName: originalName,
            mimeType: prepared.mimeType,
            imageData: prepared.data,
            textContent: nil
        ))
    }

    func addAttachmentURLs(_ urls: [URL]) {
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]
        let textExtensions: Set<String> = ["txt", "md", "markdown", "json", "csv", "swift", "py", "js", "ts", "html", "xml", "yaml", "yml", "log", "rtf"]
        let spreadsheetExtensions: Set<String> = ["xlsx", "xlsm"]
        var unsupported: [String] = []
        for url in urls {
            let ext = url.pathExtension.lowercased()
            if imageExtensions.contains(ext) {
                if let data = try? Data(contentsOf: url) {
                    addImageData(data, originalName: url.lastPathComponent)
                }
            } else if spreadsheetExtensions.contains(ext) {
                do {
                    let text = try XLSXExtractor.extractText(from: url)
                    addTextContent(text, originalName: url.lastPathComponent)
                } catch {
                    setCurrentError("Sešit \(url.lastPathComponent) se nepodařilo přečíst: \(error.localizedDescription)")
                }
            } else if textExtensions.contains(ext) {
                if let data = try? Data(contentsOf: url),
                   let text = TextFileDecoder.decode(data) {
                    addTextContent(text, originalName: url.lastPathComponent)
                } else {
                    unsupported.append(url.lastPathComponent)
                }
            } else {
                unsupported.append(url.lastPathComponent)
            }
        }
        if !unsupported.isEmpty {
            setCurrentError("Nepodporovaný typ přílohy: \(unsupported.joined(separator: ", ")). Podporuju obrázky (PNG/JPG/WebP), textové soubory a sešity Excel (.xlsx).")
        }
    }

    func addTextContent(_ text: String, originalName: String) {
        let limit = 120_000
        let truncated = text.count > limit
            ? String(text.prefix(limit)) + "\n\n[… text zkrácen, soubor byl příliš velký …]"
            : text
        composerAttachments.append(PendingAttachment(
            originalName: originalName,
            mimeType: "text/plain",
            imageData: nil,
            textContent: truncated
        ))
    }

    /// Vloží obrázek ze schránky (např. screenshot z CleanShotu / Cmd+Shift+4 → kopírovat).
    @discardableResult
    func pasteImageFromClipboard() -> Bool {
        let pasteboard = NSPasteboard.general
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            addAttachmentURLs(urls)
            return true
        }
        if let image = NSImage(pasteboard: pasteboard),
           let data = ChatTextView.pngData(from: image) {
            addImageData(data, originalName: "obrázek ze schránky.png")
            return true
        }
        setCurrentError("Ve schránce není obrázek ani soubor. Nejdřív zkopíruj screenshot (Cmd+Shift+4, pak Ctrl) nebo obrázek.")
        return false
    }

    /// Interaktivní screenshot systému do schránky, pak se rovnou přiloží.
    func captureScreenshot() {
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-c"]
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard pasteboard.changeCount != before else { return } // uživatel zrušil výběr
                _ = self?.pasteImageFromClipboard()
            }
        }
        do {
            try process.run()
        } catch {
            setCurrentError("Snímek obrazovky se nepodařilo spustit: \(error.localizedDescription)")
        }
    }

    func openAttachmentPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        var allowed: [UTType] = [.image, .plainText, .text, .commaSeparatedText]
        for ext in ["xlsx", "xlsm"] {
            if let type = UTType(filenameExtension: ext), !allowed.contains(type) {
                allowed.append(type)
            }
        }
        panel.allowedContentTypes = allowed
        panel.prompt = "Přiložit"
        panel.message = "Vyber obrázky, textové soubory nebo sešity Excel (.xlsx)"
        if panel.runModal() == .OK {
            addAttachmentURLs(panel.urls)
        }
    }

    /// Velké screenshoty zmenší na max. 2048 px a převede na JPEG (menší payload pro API).
    nonisolated static func preparedImageData(_ data: Data) -> (data: Data, mimeType: String) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2048,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else {
            return (data, "image/png")
        }
        let representation = NSBitmapImageRep(cgImage: thumbnail)
        guard let jpeg = representation.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
            return (data, "image/png")
        }
        return (jpeg, "image/jpeg")
    }

    // MARK: - Export do souborů

    private func slug(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "cs"))
        let scalars = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "-" }
        let slug = scalars.joined().split(separator: "-").joined(separator: "-")
        return slug.isEmpty ? "lumichat-export" : String(slug.prefix(60))
    }

    private func saveWithPanel(content: String, suggestedFileName: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = suggestedFileName
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try Data(content.utf8).write(to: url, options: [.atomic])
                setCurrentError(nil)
            } catch {
                setCurrentError("Soubor se nepodařilo uložit: \(error.localizedDescription)")
            }
        }
    }

    /// Uloží jednu odpověď asistenta jako .md soubor (typicky zadání/přehled pro agenta).
    func exportAssistantMessage(_ content: String) {
        let title = selectedConversation?.title ?? "odpoved"
        saveWithPanel(content: content, suggestedFileName: "\(slug(title)).md")
    }

    /// Export celé konverzace do jednoho .md souboru.
    func exportCurrentConversation() {
        guard let conversation = selectedConversation else { return }
        saveWithPanel(content: conversation.markdownExport, suggestedFileName: "\(slug(conversation.title)).md")
    }

    /// Když uživatel zavřel okno (aplikace dál běží v menu baru) nebo je vpředu jiná aplikace,
    /// pošleme lokální notifikaci, že odpověď doběhla. Generování samo na zavření okna nijak nereaguje – běží dál.
    private func notifyConversationFinished(title: String) {
        let hasVisibleWindow = NSApp.windows.contains { $0.isVisible && $0.canBecomeKey }
        guard !NSApp.isActive || !hasVisibleWindow else { return }
        let center = UNUserNotificationCenter.current()
        func deliver() {
            let content = UNMutableNotificationContent()
            content.title = "Lumichat"
            content.body = "Odpověď v konverzaci „\(title)“ je hotová."
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            center.add(request, withCompletionHandler: nil)
        }
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                deliver()
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    if granted { deliver() }
                }
            default:
                break
            }
        }
    }

    // MARK: - Názvy konverzací

    func beginRenaming(_ conversation: Conversation) {
        renamingConversationID = conversation.id
        renameDraft = conversation.title
        showRenameDialog = true
    }

    func commitRename() {
        let newTitle = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = renamingConversationID, !newTitle.isEmpty,
           let index = conversations.firstIndex(where: { $0.id == id }) {
            conversations[index].title = String(newTitle.prefix(80))
            conversations[index].titleEdited = true
            conversations[index].touch()
            save()
        }
        showRenameDialog = false
        renamingConversationID = nil
    }

    /// Po prvním úspěšném běhu nechá model vymyslet krátký název podle obsahu.
    /// Při jakékoli chybě potichu nechá název odvozený z první zprávy a zkusí to znovu
    /// při příštím úspěšném běhu. Ručně přejmenované ani už vygenerované názvy nepřepisuje.
    private func maybeGenerateTitle(conversationID: UUID) {
        guard !generatingTitleIDs.contains(conversationID),
              let conversation = conversations.first(where: { $0.id == conversationID }),
              !conversation.titleEdited,
              !conversation.titleGenerated,
              let firstUser = conversation.messages.first(where: { $0.role == .user })?.content,
              let firstAssistant = conversation.messages.first(where: { $0.role == .assistant && !$0.content.isEmpty })?.content,
              let apiKey = apiKey(for: conversation.provider), !apiKey.isEmpty else { return }
        generatingTitleIDs.insert(conversationID)
        let provider = conversation.provider
        let model = conversation.model
        let messages = TitleGenerator.requestMessages(firstUser: firstUser, firstAssistant: firstAssistant)
        Task { [weak self] in
            guard let self else { return }
            defer { self.generatingTitleIDs.remove(conversationID) }
            do {
                var raw = ""
                let request = ChatCompletionRequest(model: model, messages: messages, stream: true, temperature: 0.2)
                for try await chunk in self.providerClient.stream(request: request, provider: provider, apiKey: apiKey, sessionID: conversationID.uuidString) {
                    raw += chunk.content
                    if raw.count > 120 { break }
                }
                guard let title = TitleGenerator.cleanTitle(raw),
                      let index = self.conversations.firstIndex(where: { $0.id == conversationID }),
                      !self.conversations[index].titleEdited else { return }
                self.conversations[index].title = title
                self.conversations[index].titleGenerated = true
                self.conversations[index].touch()
                self.save()
            } catch {
                // Název není kritický – při chybě zůstane původní.
            }
        }
    }

    // MARK: - Schvalování nástrojů

    private func isFileTool(_ name: String) -> Bool {
        name == FileToolExecutor.writeToolName
            || name == FileToolExecutor.readToolName
            || name == FileToolExecutor.listToolName
    }

    /// Webové nástroje jen čtou (fetch/inspect stránky) – v režimu „Povolit soubory“ běží bez ptaní jako soubory.
    private func isWebTool(_ name: String) -> Bool {
        name == WebFetchToolExecutor.toolName || name == WebInspectToolExecutor.toolName
    }

    /// Zda aktuální režim (a seznam „vždy povolit“) dovolí nástroj bez ptaní.
    private func autoAllows(_ call: ToolCall) -> Bool {
        // Otázka modelu je neškodná a uživatel na ni odpovídá přímo v její kartě – zvlášť neschvalovat.
        if call.name == QuestionToolExecutor.toolName { return true }
        switch settings.approvalMode {
        case .all:
            return true
        case .files:
            if isFileTool(call.name) || isWebTool(call.name) { return true }
        case .ask:
            break
        }
        // V režimu „Ptát se“ soubory schvaluje uživatel pokaždé – „vždy povolit“ se na ně nevztahuje
        // (výjimka: list_directory, u kterého dává „vždy povolit“ smysl už dnes).
        if isFileTool(call.name) {
            return call.name == FileToolExecutor.listToolName
                && settings.alwaysAllowedTools.contains(call.name)
        }
        return settings.alwaysAllowedTools.contains(call.name)
    }

    func setApprovalMode(_ mode: ApprovalMode) {
        settings.approvalMode = mode
        // Čekající karty, které nový režim už dovolí, rovnou odešleme jako povolené.
        for (conversationID, pending) in pendingApprovals where autoAllows(pending.call) {
            resolveApproval(allow: true, always: false, conversationID: conversationID)
        }
    }

    func requestApproval(_ call: ToolCall, conversationID: UUID) async -> Bool {
        if autoAllows(call) { return true }
        return await withCheckedContinuation { continuation in
            approvalContinuations[conversationID] = continuation
            pendingApprovals[conversationID] = PendingApproval(conversationID: conversationID, call: call)
        }
    }

    func resolveApproval(allow: Bool, always: Bool, conversationID: UUID) {
        guard let pending = pendingApprovals[conversationID], let continuation = approvalContinuations[conversationID] else { return }
        if allow && always {
            settings.alwaysAllowedTools.insert(pending.call.name)
        }
        pendingApprovals[conversationID] = nil
        approvalContinuations[conversationID] = nil
        continuation.resume(returning: allow)
    }

    // MARK: - Otázky modelu (ask_question)

    func requestQuestion(_ request: QuestionRequest, conversationID: UUID) async -> String? {
        await withCheckedContinuation { continuation in
            questionContinuations[conversationID] = continuation
            pendingQuestions[conversationID] = PendingQuestion(
                conversationID: conversationID,
                question: request.question,
                options: request.options
            )
        }
    }

    func resolveQuestion(answer: String?, conversationID: UUID) {
        guard pendingQuestions[conversationID] != nil, let continuation = questionContinuations[conversationID] else { return }
        pendingQuestions[conversationID] = nil
        questionContinuations[conversationID] = nil
        let trimmed = answer?.trimmingCharacters(in: .whitespacesAndNewlines)
        continuation.resume(returning: (trimmed?.isEmpty == false) ? trimmed : nil)
    }

    // MARK: - Pomocné

    func openSettings() {
        // macOS 14 přejmenoval showPreferencesWindow: na showSettingsWindow: – zkusíme obě varianty.
        for name in ["showSettingsWindow:", "showPreferencesWindow:"] {
            if NSApp.sendAction(NSSelectorFromString(name), to: nil, from: nil) {
                return
            }
        }
    }

    func save() {
        try? store.saveAll(conversations)
    }

    func toolCall(for toolCallId: String) -> ToolCall? {
        for conversation in conversations {
            for message in conversation.messages {
                if let calls = message.toolCalls, let call = calls.first(where: { $0.id == toolCallId }) {
                    return call
                }
            }
        }
        return nil
    }

    func toolName(for toolCallId: String) -> String {
        toolCall(for: toolCallId)?.name ?? "nástroj"
    }

    /// Označí blok kódu jako právě zkopírovaný (tlačítko na chvíli ukáže „Zkopírováno“).
    func markCodeCopied(_ code: String) {
        copiedCode = code
        let token = UUID()
        copiedCodeToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.copiedCodeToken == token else { return }
            self.copiedCode = nil
        }
    }

    // MARK: - Náhled souboru

    func openFilePreview(path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        // Relativní cesty (model je často píše bez /Users/…) patří do domovského adresáře,
        // stejně jako je řeší FileToolExecutor při zápisu/čtení.
        let url = expanded.hasPrefix("/")
            ? URL(fileURLWithPath: expanded)
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(expanded)
        openFilePreview(url: url)
    }

    func openToolFilePreview(toolCallId: String?) {
        guard let toolCallId,
              let call = toolCall(for: toolCallId),
              let args = JSONValue(jsonString: call.arguments),
              let path = args["path"]?.stringValue else { return }
        openFilePreview(path: path)
    }

    func openFilePreview(url: URL) {
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            do {
                text = try String(contentsOf: url, encoding: .utf16)
            } catch {
                setCurrentError("Soubor se nepodařilo otevřít: \(url.path)")
                return
            }
        }
        let limit = 200_000
        let truncated = text.count > limit
        filePreview = FilePreview(
            url: url,
            content: truncated ? String(text.prefix(limit)) + "\n\n[… zkráceno …]" : text,
            isTruncated: truncated
        )
    }
}
