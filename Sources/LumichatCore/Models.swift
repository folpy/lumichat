import Foundation

// MARK: - Poskytovatel (OpenRouter / DeepSeek / OpenCode Go)

/// Úroveň úsilí přemýšlení (reasoning effort) – posílá se jako `reasoning_effort`.
public enum ReasoningEffort: String, Codable, CaseIterable, Sendable, Identifiable {
    case none
    case minimal
    case low
    case medium
    case high
    case xhigh
    case max

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "Vypnout"
        case .minimal: return "Minimální"
        case .low: return "Nízká"
        case .medium: return "Střední"
        case .high: return "Vysoká"
        case .xhigh: return "Velmi vysoká"
        case .max: return "Maximální"
        }
    }
}

public enum ProviderKind: String, Codable, CaseIterable, Sendable {
    case openRouter
    case deepSeek
    case openCodeGo

    public var displayName: String {
        switch self {
        case .openRouter: return "OpenRouter"
        case .deepSeek: return "DeepSeek"
        case .openCodeGo: return "OpenCode Go"
        }
    }

    public var baseURL: URL {
        switch self {
        case .openRouter: return URL(string: "https://openrouter.ai/api/v1")!
        case .deepSeek: return URL(string: "https://api.deepseek.com")!
        case .openCodeGo: return URL(string: "https://opencode.ai/inference/go/openai/v1")!
        }
    }

    /// Adresa seznamu modelů. OpenCode Go ho má mimo OpenAI-kompatibilní base URL.
    public var modelsURL: URL {
        switch self {
        case .openRouter: return baseURL.appendingPathComponent("models")
        case .deepSeek: return baseURL.appendingPathComponent("models")
        case .openCodeGo: return URL(string: "https://opencode.ai/inference/go/v1/models")!
        }
    }

    /// Poskytovatelé, jejichž seznam modelů se načítá z API (a cachuje na disk).
    public var hasDynamicModels: Bool { true }

    /// Vestavěné modely pro DeepSeek – slouží jako náhrada před načtením z API
    /// a jako zdroj známých názvů a podporovaných úrovní effortu.
    public var staticModels: [AIModel] {
        switch self {
        case .openRouter, .openCodeGo: return []
        case .deepSeek: return [
            AIModel(id: "deepseek-chat", name: "DeepSeek Chat (V3)", reasoningEfforts: [.none, .low, .high, .max]),
            AIModel(id: "deepseek-reasoner", name: "DeepSeek Reasoner (R1)", reasoningEfforts: [.none, .low, .high, .max]),
        ]
        }
    }

    public func staticModel(id: String) -> AIModel? {
        staticModels.first { $0.id == id }
    }

    public var defaultModel: String {
        switch self {
        case .openRouter: return "openai/gpt-4o-mini"
        case .deepSeek: return "deepseek-chat"
        case .openCodeGo: return "deepseek-v4.1-flash"
        }
    }

    /// OpenCode Go vyžaduje stabilní ID konverzace v hlavičce `x-opencode-session`.
    public var usesOpenCodeSessionHeader: Bool { self == .openCodeGo }

    /// Účet v Keychain pro tento klíč.
    public var keychainAccount: String { rawValue }
}

public struct AIModel: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String          // např. "anthropic/claude-sonnet-4" nebo "deepseek-chat"
    public var name: String
    /// Podporované úrovně effortu podle metadat poskytovatele; nil = model je neuvádí.
    public var reasoningEfforts: [ReasoningEffort]?

    public init(id: String, name: String? = nil, reasoningEfforts: [ReasoningEffort]? = nil) {
        self.id = id
        self.name = name ?? id
        self.reasoningEfforts = reasoningEfforts
    }
}

// MARK: - Zprávy

public enum MessageRole: String, Codable, Sendable {
    case system, user, assistant, tool
}

public struct ToolCall: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var arguments: String   // JSON řetězec, může se streamovat po částech

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }

    // API formát: {"id": "...", "type": "function", "function": {"name": "...", "arguments": "..."}}
    // Uložení na disk používá stejný formát, takže konverzace jdou přímo poslat zpět API.
    enum CodingKeys: String, CodingKey { case id, type, function }
    enum FunctionKeys: String, CodingKey { case name, arguments }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        _ = try? container.decodeIfPresent(String.self, forKey: .type)
        if let fn = try? container.nestedContainer(keyedBy: FunctionKeys.self, forKey: .function) {
            name = (try? fn.decodeIfPresent(String.self, forKey: .name)) ?? ""
            arguments = (try? fn.decodeIfPresent(String.self, forKey: .arguments)) ?? ""
        } else {
            name = ""
            arguments = ""
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode("function", forKey: .type)
        var fn = container.nestedContainer(keyedBy: FunctionKeys.self, forKey: .function)
        try fn.encode(name, forKey: .name)
        try fn.encode(arguments, forKey: .arguments)
    }
}

/// Příloha zprávy. Obrázky mají storedFileName (relativní cestu v Application Support/Lumichat/attachments/),
/// textové soubory se ukládají přímo do obsahu zprávy a storedFileName je nil.
public struct StoredAttachment: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var originalName: String
    public var mimeType: String
    public var storedFileName: String?

    public init(id: UUID = UUID(), originalName: String, mimeType: String, storedFileName: String? = nil) {
        self.id = id
        self.originalName = originalName
        self.mimeType = mimeType
        self.storedFileName = storedFileName
    }
}

public struct StoredMessage: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var role: MessageRole
    public var content: String
    public var reasoning: String?
    public var toolCalls: [ToolCall]?
    public var toolCallId: String?
    public var attachments: [StoredAttachment]?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        role: MessageRole,
        content: String = "",
        reasoning: String? = nil,
        toolCalls: [ToolCall]? = nil,
        toolCallId: String? = nil,
        attachments: [StoredAttachment]? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.reasoning = reasoning
        self.toolCalls = toolCalls
        self.toolCallId = toolCallId
        self.attachments = attachments
        self.createdAt = createdAt
    }
}

public struct Conversation: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    /// true = uživatel název ručně přejmenoval; automatické pojmenování už ho nepřepíše.
    public var titleEdited: Bool = false
    /// true = název už vygeneroval model; nepokoušet se znovu (starší konverzace mají false
    /// a název se jim doplní při příštím úspěšném běhu).
    public var titleGenerated: Bool = false
    /// Datum archivace; nil = aktivní konverzace (v hlavním seznamu sidebaru).
    public var archivedAt: Date?
    public var provider: ProviderKind
    public var model: String
    public var createdAt: Date
    public var updatedAt: Date
    public var messages: [StoredMessage]

    public init(
        id: UUID = UUID(),
        title: String = "Nová konverzace",
        titleEdited: Bool = false,
        titleGenerated: Bool = false,
        archivedAt: Date?? = nil,
        provider: ProviderKind,
        model: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        messages: [StoredMessage] = []
    ) {
        self.id = id
        self.title = title
        self.titleEdited = titleEdited
        self.titleGenerated = titleGenerated
        self.archivedAt = archivedAt ?? nil
        self.provider = provider
        self.model = model
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
    }

    // Vlastní Codable kvůli zpětné kompatibilitě: starší JSONy nemají titleEdited/titleGenerated.
    enum CodingKeys: String, CodingKey {
        case id, title, titleEdited, titleGenerated, archivedAt, provider, model, createdAt, updatedAt, messages
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? "Nová konverzace"
        titleEdited = try container.decodeIfPresent(Bool.self, forKey: .titleEdited) ?? false
        titleGenerated = try container.decodeIfPresent(Bool.self, forKey: .titleGenerated) ?? false
        archivedAt = try container.decodeIfPresent(Date.self, forKey: .archivedAt)
        provider = try container.decode(ProviderKind.self, forKey: .provider)
        model = try container.decode(String.self, forKey: .model)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        messages = try container.decodeIfPresent([StoredMessage].self, forKey: .messages) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(titleEdited, forKey: .titleEdited)
        try container.encode(titleGenerated, forKey: .titleGenerated)
        try container.encodeIfPresent(archivedAt, forKey: .archivedAt)
        try container.encode(provider, forKey: .provider)
        try container.encode(model, forKey: .model)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(messages, forKey: .messages)
    }

    public mutating func touch() { updatedAt = Date() }
}

/// Pomocník pro automatické názvy konverzací podle obsahu.
public enum TitleGenerator {
    /// Vyčistí surovou odpověď modelu na použitelný název (nil = nepoužitelná odpověď).
    public static func cleanTitle(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // Jen první řádek, bez uvozovek/backticků, bez koncové tečky.
        text = text.components(separatedBy: "\n").first ?? text
        text = text.trimmingCharacters(in: .whitespaces)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"„“«»'`"))
        text = text.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix(".") { text = String(text.dropLast()) }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return String(text.prefix(60))
    }

    public static func requestMessages(firstUser: String, firstAssistant: String) -> [APIMessage] {
        [
            APIMessage(role: .system, content: "Jsi pomocník na pojmenování chatu. Vymysli krátký výstižný název v češtině, maximálně 6 slov, bez uvozovek a bez tečky na konci. Vrať pouze název."),
            APIMessage(role: .user, content: "Uživatel: \(String(firstUser.prefix(500)))\nAsistent: \(String(firstAssistant.prefix(500)))\n\nNázev chatu:")
        ]
    }
}

// MARK: - API formát (OpenAI-kompatibilní, sdílí OpenRouter i DeepSeek)

public struct ChatToolDefinition: Codable, Equatable, Sendable {
    public var type: String = "function"
    public var name: String
    public var description: String?
    public var parameters: JSONValue

    public init(name: String, description: String? = nil, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }

    enum CodingKeys: String, CodingKey { case type, function }
    enum FunctionKeys: String, CodingKey { case name, description, parameters }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        _ = try container.decodeIfPresent(String.self, forKey: .type)
        let fn = try container.nestedContainer(keyedBy: FunctionKeys.self, forKey: .function)
        name = try fn.decode(String.self, forKey: .name)
        description = try fn.decodeIfPresent(String.self, forKey: .description)
        parameters = try fn.decodeIfPresent(JSONValue.self, forKey: .parameters) ?? .object([:])
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        var fn = container.nestedContainer(keyedBy: FunctionKeys.self, forKey: .function)
        try fn.encode(name, forKey: .name)
        try fn.encodeIfPresent(description, forKey: .description)
        try fn.encode(parameters, forKey: .parameters)
    }
}

/// Obrázek pro multimodalní zprávu (OpenAI formát image_url s data URL).
public struct APIImageAttachment: Equatable, Sendable {
    public var mimeType: String
    public var base64: String
    public init(mimeType: String, base64: String) {
        self.mimeType = mimeType
        self.base64 = base64
    }
    public var dataURL: String { "data:\(mimeType);base64,\(base64)" }
}

public struct APIMessage: Codable, Equatable, Sendable {
    public var role: MessageRole
    public var content: String?
    public var reasoningContent: String?   // DeepSeek reasoner vrací reasoning_content
    public var toolCalls: [ToolCall]?
    public var toolCallId: String?
    public var name: String?
    public var imageAttachments: [APIImageAttachment] = []

    public init(
        role: MessageRole,
        content: String? = nil,
        reasoningContent: String? = nil,
        toolCalls: [ToolCall]? = nil,
        toolCallId: String? = nil,
        name: String? = nil,
        imageAttachments: [APIImageAttachment] = []
    ) {
        self.role = role
        self.content = content
        self.reasoningContent = reasoningContent
        self.toolCalls = toolCalls
        self.toolCallId = toolCallId
        self.name = name
        self.imageAttachments = imageAttachments
    }

    public init(stored: StoredMessage, imageAttachments: [APIImageAttachment] = []) {
        role = stored.role
        content = stored.content.isEmpty && stored.toolCalls != nil ? nil : stored.content
        reasoningContent = stored.reasoning
        toolCalls = stored.toolCalls
        toolCallId = stored.toolCallId
        name = stored.role == .tool ? nil : nil
        self.imageAttachments = imageAttachments
    }

    enum CodingKeys: String, CodingKey {
        case role, content, reasoningContent = "reasoning_content", reasoning, toolCalls = "tool_calls", toolCallId = "tool_call_id", name
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = try container.decode(MessageRole.self, forKey: .role)
        imageAttachments = []
        let rawContent = try container.decodeIfPresent(JSONValue.self, forKey: .content)
        if case .string(let text) = rawContent {
            content = text
        } else if case .array(let parts) = rawContent {
            var texts: [String] = []
            var images: [APIImageAttachment] = []
            for part in parts {
                switch part["type"]?.stringValue {
                case "text":
                    if let text = part["text"]?.stringValue { texts.append(text) }
                case "image_url":
                    if let url = part["image_url"]?["url"]?.stringValue,
                       let parsed = Self.parseDataURL(url) {
                        images.append(parsed)
                    }
                default:
                    break
                }
            }
            content = texts.joined(separator: "\n")
            imageAttachments = images
        } else {
            content = nil
        }
        reasoningContent = try container.decodeIfPresent(String.self, forKey: .reasoningContent)
            ?? container.decodeIfPresent(String.self, forKey: .reasoning)
        toolCalls = try container.decodeIfPresent([ToolCall].self, forKey: .toolCalls)
        toolCallId = try container.decodeIfPresent(String.self, forKey: .toolCallId)
        name = try container.decodeIfPresent(String.self, forKey: .name)
    }

    static func parseDataURL(_ url: String) -> APIImageAttachment? {
        guard url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") else { return nil }
        let header = String(url[url.index(url.startIndex, offsetBy: 5)..<comma])
        let mime = header.split(separator: ";").first.map(String.init) ?? "image/png"
        let base64 = String(url[url.index(after: comma)...])
        return APIImageAttachment(mimeType: mime, base64: base64)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        if !imageAttachments.isEmpty {
            // Multimodální formát: content jako pole částí (text + image_url).
            var parts: [JSONValue] = []
            if let content, !content.isEmpty {
                parts.append(.object(["type": .string("text"), "text": .string(content)]))
            }
            for image in imageAttachments {
                parts.append(.object([
                    "type": .string("image_url"),
                    "image_url": .object(["url": .string(image.dataURL)]),
                ]))
            }
            try container.encode(JSONValue.array(parts), forKey: .content)
        } else if role == .assistant, let toolCalls, !toolCalls.isEmpty {
            try container.encodeIfPresent(content, forKey: .content)
            try container.encode(toolCalls, forKey: .toolCalls)
        } else {
            try container.encode(content ?? "", forKey: .content)
        }
        if role == .tool {
            try container.encodeIfPresent(toolCallId, forKey: .toolCallId)
        }
    }
}

public struct ChatCompletionRequest: Codable, Sendable {
    public var model: String
    public var messages: [APIMessage]
    public var stream: Bool
    public var temperature: Double?
    public var reasoningEffort: ReasoningEffort?
    public var tools: [ChatToolDefinition]?
    public var toolChoice: String?

    enum CodingKeys: String, CodingKey {
        case model, messages, stream, temperature, tools
        case reasoningEffort = "reasoning_effort"
        case toolChoice = "tool_choice"
    }

    public init(
        model: String,
        messages: [APIMessage],
        stream: Bool = true,
        temperature: Double? = nil,
        reasoningEffort: ReasoningEffort? = nil,
        tools: [ChatToolDefinition]? = nil
    ) {
        self.model = model
        self.messages = messages
        self.stream = stream
        self.temperature = temperature
        self.reasoningEffort = reasoningEffort
        self.tools = tools?.isEmpty == false ? tools : nil
        self.toolChoice = tools?.isEmpty == false ? "auto" : nil
    }
}

extension Conversation {
    /// Markdown export celé konverzace – vhodný např. jako podklad/zadání pro další práci.
    public var markdownExport: String {
        var lines: [String] = []
        lines.append("# \(title)")
        lines.append("")
        lines.append("Exportováno z Lumichatu · poskytovatel: \(provider.displayName) · model: \(model)")
        lines.append("")
        for message in messages {
            switch message.role {
            case .user:
                lines.append("## Uživatel")
                lines.append("")
                lines.append(message.content)
                if let attachments = message.attachments, !attachments.isEmpty {
                    lines.append("")
                    lines.append("_Přílohy: \(attachments.map(\.originalName).joined(separator: ", "))_")
                }
            case .assistant:
                lines.append("## Asistent")
                lines.append("")
                if let reasoning = message.reasoning, !reasoning.isEmpty {
                    lines.append("<details><summary>Přemýšlení</summary>")
                    lines.append("")
                    lines.append(reasoning)
                    lines.append("")
                    lines.append("</details>")
                    lines.append("")
                }
                lines.append(message.content)
                if let toolCalls = message.toolCalls, !toolCalls.isEmpty {
                    lines.append("")
                    for call in toolCalls {
                        lines.append("- Nástroj: `\(call.name)` – argumenty: `\(call.arguments)`")
                    }
                }
            case .tool:
                lines.append("## Nástroj")
                lines.append("")
                lines.append(message.content)
            case .system:
                continue
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}


/// Uspořádá zprávy do sekvence přijatelné pro chat API: výsledek nástroje musí
/// bezprostředně následovat zprávu asistenta s jeho voláním a každé volání musí mít výsledek.
/// Opravuje historii poškozenou přerušeným během (chybějící výsledky doplní) i starší záznamy,
/// kde výsledky nástrojů skončily až za další zprávou asistenta. Osamocené výsledky zahodí.
public enum ToolSequenceNormalizer {
    public static func normalized(_ messages: [StoredMessage]) -> [StoredMessage] {
        var resultsByCallId: [String: StoredMessage] = [:]
        for message in messages where message.role == .tool {
            guard let callId = message.toolCallId, resultsByCallId[callId] == nil else { continue }
            resultsByCallId[callId] = message
        }

        var output: [StoredMessage] = []
        output.reserveCapacity(messages.count)
        var usedResults: Set<String> = []
        for message in messages where message.role != .tool {
            output.append(message)
            guard message.role == .assistant, let calls = message.toolCalls, !calls.isEmpty else { continue }
            for call in calls {
                if let result = resultsByCallId[call.id], !usedResults.contains(call.id) {
                    output.append(result)
                    usedResults.insert(call.id)
                } else {
                    output.append(StoredMessage(
                        role: .tool,
                        content: "Výsledek nástroje \(call.name) není k dispozici – volání nebylo dokončeno (běh byl zastaven nebo přerušen).",
                        toolCallId: call.id
                    ))
                }
            }
        }
        return output
    }
}

/// Obrázky z posledního obrázkového výsledku nástroje v daném běhu (např. finální screenshot
/// z Chrome MCP) přesune do navazující finální odpovědi asistenta, aby byly vidět rovnou
/// u odpovědi, ne jen v kartě nástroje. Mezivýsledky (prázdné/mezikrokové screenshoty)
/// zůstanou v kartě nástroje a nedělají v odpovědi prázdnou mezeru.
public enum ToolImageDisplayNormalizer {
    public static func normalized(_ messages: [StoredMessage]) -> [StoredMessage] {
        var result = messages
        var hoistedAttachmentIDs = Set<UUID>()

        for i in result.indices {
            let message = result[i]
            guard message.role == .assistant,
                  !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (message.toolCalls ?? []).isEmpty else { continue }
            var images: [StoredAttachment]?
            var j = i - 1
            while j >= 0 {
                let previous = result[j]
                if previous.role == .user { break }
                if previous.role == .assistant,
                   !previous.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    break
                }
                if previous.role == .tool, let attachments = previous.attachments {
                    let imageAttachments = attachments.filter { $0.mimeType.hasPrefix("image/") }
                    if !imageAttachments.isEmpty {
                        images = imageAttachments
                        break
                    }
                }
                j -= 1
            }
            guard let images else { continue }
            for image in images { hoistedAttachmentIDs.insert(image.id) }
            let existing = result[i].attachments ?? []
            result[i].attachments = existing + images.filter { image in
                !existing.contains(where: { $0.id == image.id })
            }
        }

        for i in result.indices where result[i].role == .tool {
            guard let attachments = result[i].attachments else { continue }
            let remaining = attachments.filter { !hoistedAttachmentIDs.contains($0.id) }
            result[i].attachments = remaining.isEmpty ? nil : remaining
        }
        return result
    }
}

extension ToolCall {
    /// Srozumitelný popis činnosti pro chat místo technického názvu nástroje a JSON argumentů
    /// (např. místo `list_directory {"path":"Sites/dev"}` → „Prohlíží složku Sites/dev“).
    public var activityDescription: String {
        let args = JSONValue(jsonString: arguments)
        let path = args?["path"]?.stringValue
        let urlHost = args?["url"]?.stringValue.flatMap { WebURLNormalizer.hostLabel($0) }
        switch name {
        case "list_directory":
            return "Prohlíží projekt"
        case "read_file":
            return "Čte podklady v projektu"
        case "write_file":
            return path.map { "Ukládá soubor \($0)" } ?? "Ukládá soubor"
        case "ask_question":
            return "Ptá se tě na doplňující otázku"
        case "fetch_url":
            return urlHost.map { "Stahuje stránku \($0)" } ?? "Stahuje stránku z webu"
        case "inspect_url":
            return urlHost.map { "Otevírá stránku \($0) v prohlížeči" } ?? "Otevírá stránku v prohlížeči"
        default:
            // MCP nástroje se exponují jako "<server>__<tool_name>".
            let toolPart = name.components(separatedBy: "__").last ?? name
            let human = toolPart
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "-", with: " ")
                .trimmingCharacters(in: .whitespaces)
            return human.isEmpty ? "Používá nástroj" : "Používá nástroj: \(human)"
        }
    }
}

extension StoredMessage {
    /// Jednořádkové shrnutí výsledku nástroje pro chat (plný obsah zůstává skrytý,
    /// dokud uživatel nezapne podrobnosti nebo výsledek jednotlivě nerozbalí).
    public func toolResultSummary(toolName: String) -> String {
        let content = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if content.hasPrefix("Chyba nástroje") || content.hasPrefix("Uživatel zamítl") {
            return String((content.split(separator: "\n").first.map(String.init) ?? content).prefix(160))
        }
        if toolName == "write_file" {
            return content
        }
        if toolName == "fetch_url" || toolName == "inspect_url" {
            // První řádek výsledku nese URL/stav/titulek – to je pro náhled kroku to podstatné.
            return String((content.split(separator: "\n").first.map(String.init) ?? content).prefix(160))
        }
        if toolName == "ask_question" {
            let answer = content.components(separatedBy: "\n").dropFirst()
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            return answer.isEmpty ? "bez odpovědi" : "odpověděl: \(String(answer.prefix(80)))"
        }
        return "hotovo"
    }
}

/// Jedno pravidlo/instrukce pro agenty – udržované jako seznam v nastavení,
/// odesílá se modelu v systémovém promptu (pokud je zapnuté).
public struct AgentRule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID = UUID()
    public var text: String
    public var isEnabled: Bool = true

    public init(id: UUID = UUID(), text: String, isEnabled: Bool = true) {
        self.id = id
        self.text = text
        self.isEnabled = isEnabled
    }
}

public enum SystemPromptComposer {
    /// Složí systémový prompt z volného základu a zapnutých pravidel.
    public static func compose(base: String, rules: [AgentRule]) -> String {
        var parts: [String] = []
        let trimmedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBase.isEmpty { parts.append(trimmedBase) }
        let enabled = rules
            .filter { $0.isEnabled }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !enabled.isEmpty {
            parts.append("Pravidla, která musíš dodržovat:\n" + enabled.map { "- \($0)" }.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }
}

/// Řazení sidebaru podle dnů: Dnes / Včera / Starší (podle poslední aktivity).
public enum ConversationGrouping {
    public static func groups(
        _ conversations: [Conversation],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [(title: String, items: [Conversation])] {
        let sorted = conversations.sorted { $0.updatedAt > $1.updatedAt }
        var today: [Conversation] = []
        var yesterday: [Conversation] = []
        var older: [Conversation] = []
        let startToday = calendar.startOfDay(for: now)
        let startYesterday = calendar.date(byAdding: .day, value: -1, to: startToday) ?? startToday
        for conversation in sorted {
            let day = calendar.startOfDay(for: conversation.updatedAt)
            if day >= startToday {
                today.append(conversation)
            } else if day == startYesterday {
                yesterday.append(conversation)
            } else {
                older.append(conversation)
            }
        }
        var result: [(title: String, items: [Conversation])] = []
        if !today.isEmpty { result.append(("Dnes", today)) }
        if !yesterday.isEmpty { result.append(("Včera", yesterday)) }
        if !older.isEmpty { result.append(("Starší", older)) }
        return result
    }
}
