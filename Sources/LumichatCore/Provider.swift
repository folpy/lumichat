import Foundation

// MARK: - Chyby

public enum ProviderError: Error, LocalizedError {
    case missingAPIKey(ProviderKind)
    case http(status: Int, message: String?)
    case streamError(String)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider):
            return "Chybí API klíč pro \(provider.displayName). Doplň ho v Nastavení (Cmd+,)."
        case .http(let status, let message):
            let base: String
            switch status {
            case 401, 403: base = "Neplatný API klíč."
            case 429: base = "Příliš mnoho požadavků (limit / nedostatek kreditu)."
            case 404: base = "Model nebo koncový bod nebyl nalezen."
            default: base = "HTTP chyba \(status)."
            }
            return message.map { "\(base) \($0)" } ?? base
        case .streamError(let message):
            return message
        case .decoding(let message):
            return "Nepodařilo se zpracovat odpověď serveru: \(message)"
        }
    }
}

// MARK: - Streaming (SSE)

public struct ToolCallFragment: Equatable, Sendable {
    public var index: Int
    public var id: String?
    public var name: String?
    public var argumentsDelta: String?
    public init(index: Int, id: String? = nil, name: String? = nil, argumentsDelta: String? = nil) {
        self.index = index; self.id = id; self.name = name; self.argumentsDelta = argumentsDelta
    }
}

public struct DeltaChunk: Equatable, Sendable {
    public var content: String = ""
    public var reasoning: String = ""
    public var toolCallFragments: [ToolCallFragment] = []
    public var isDone: Bool = false
    public var errorMessage: String?

    public init() {}

    /// Parsuje jeden SSE payload (JSON z řádku `data: ...`).
    public static func parse(payload: String) -> DeltaChunk? {
        let trimmed = payload.trimmingCharacters(in: .whitespaces)
        if trimmed == "[DONE]" {
            var chunk = DeltaChunk(); chunk.isDone = true; return chunk
        }
        guard let json = JSONValue(jsonString: trimmed) else { return nil }

        var chunk = DeltaChunk()
        if let message = json["error"]?["message"]?.stringValue {
            chunk.errorMessage = message
            return chunk
        }
        guard let delta = json["choices"]?.arrayValue?.first?["delta"] else { return chunk }
        chunk.content = delta["content"]?.stringValue ?? ""
        // DeepSeek: reasoning_content; OpenRouter: reasoning
        chunk.reasoning = delta["reasoning_content"]?.stringValue
            ?? delta["reasoning"]?.stringValue ?? ""
        if let calls = delta["tool_calls"]?.arrayValue {
            chunk.toolCallFragments = calls.enumerated().map { offset, call in
                ToolCallFragment(
                    index: Int(call["index"]?.numberValue ?? Double(offset)),
                    id: call["id"]?.stringValue,
                    name: call["function"]?["name"]?.stringValue,
                    argumentsDelta: call["function"]?["arguments"]?.stringValue
                )
            }
        }
        return chunk
    }
}

/// Dělí příchozí bajty na SSE řádky. Funguje i s libovolným dělením chunků sítí.
public struct SSEParser {
    private var buffer: [UInt8] = []

    public init() {}

    /// Vrací payloady řádků `data: ...` dokončených v tomto chunku.
    public mutating func feed(_ bytes: [UInt8]) -> [String] {
        buffer.append(contentsOf: bytes)
        var payloads: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let lineBytes = Array(buffer[..<newline])
            buffer.removeFirst(newline + 1)
            if let payload = Self.payload(fromLine: lineBytes) {
                payloads.append(payload)
            }
        }
        return payloads
    }

    /// Poslední řádek bez newline na konci streamu.
    public mutating func finish() -> [String] {
        guard !buffer.isEmpty else { return [] }
        let lineBytes = buffer
        buffer.removeAll()
        if let payload = Self.payload(fromLine: lineBytes) { return [payload] }
        return []
    }

    private static func payload(fromLine lineBytes: [UInt8]) -> String? {
        var bytes = lineBytes
        if bytes.last == 0x0D { bytes.removeLast() } // CR
        guard let line = String(bytes: bytes, encoding: .utf8) else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("data:") else { return nil }
        return String(trimmed.dropFirst("data:".count)).trimmingCharacters(in: .whitespaces)
    }
}

/// Skládá přírůstky streamu do výsledné zprávy vč. volání nástrojů podle indexu.
public struct StreamAssembler {
    public private(set) var content: String = ""
    public private(set) var reasoning: String = ""
    private var toolCallsByIndex: [Int: ToolCall] = [:]

    public init() {}

    public mutating func apply(_ chunk: DeltaChunk) {
        content += chunk.content
        reasoning += chunk.reasoning
        for fragment in chunk.toolCallFragments {
            var call = toolCallsByIndex[fragment.index]
                ?? ToolCall(id: fragment.id ?? UUID().uuidString, name: fragment.name ?? "", arguments: "")
            if let fragmentID = fragment.id { call.id = fragmentID }
            if let name = fragment.name, !name.isEmpty { call.name = name }
            if let args = fragment.argumentsDelta { call.arguments += args }
            toolCallsByIndex[fragment.index] = call
        }
    }

    public var toolCalls: [ToolCall] {
        toolCallsByIndex.keys.sorted().compactMap { toolCallsByIndex[$0] }
    }

    public var isEmpty: Bool { content.isEmpty && reasoning.isEmpty && toolCallsByIndex.isEmpty }
}

// MARK: - Poskytovatel volání modelu

public protocol CompletionStreaming: Sendable {
    func stream(
        request: ChatCompletionRequest,
        provider: ProviderKind,
        apiKey: String,
        sessionID: String?
    ) -> AsyncThrowingStream<DeltaChunk, Error>
}

public extension CompletionStreaming {
    func stream(
        request: ChatCompletionRequest,
        provider: ProviderKind,
        apiKey: String
    ) -> AsyncThrowingStream<DeltaChunk, Error> {
        stream(request: request, provider: provider, apiKey: apiKey, sessionID: nil)
    }
}

public struct OpenAICompatibleProvider: CompletionStreaming {
    public let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    /// Vlastní User-Agent (OpenCode Go nechce obecný název HTTP knihovny).
    public static var userAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return "Lumichat/\(version ?? "1.0")"
    }

    public func makeChatRequest(
        _ request: ChatCompletionRequest,
        provider: ProviderKind,
        apiKey: String,
        sessionID: String? = nil
    ) -> URLRequest {
        var urlRequest = URLRequest(url: provider.baseURL.appendingPathComponent("chat/completions"))
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Lumichat", forHTTPHeaderField: "X-Title")
        urlRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if provider.usesOpenCodeSessionHeader {
            urlRequest.setValue(sessionID ?? UUID().uuidString, forHTTPHeaderField: "x-opencode-session")
        }
        urlRequest.timeoutInterval = 120
        let encoder = JSONEncoder()
        urlRequest.httpBody = try? encoder.encode(request)
        return urlRequest
    }

    public func makeModelsRequest(provider: ProviderKind, apiKey: String?) -> URLRequest {
        var urlRequest = URLRequest(url: provider.modelsURL)
        urlRequest.httpMethod = "GET"
        urlRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if let apiKey, !apiKey.isEmpty {
            urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        urlRequest.timeoutInterval = 30
        return urlRequest
    }

    public func fetchModels(provider: ProviderKind, apiKey: String?) async throws -> [AIModel] {
        let request = makeModelsRequest(provider: provider, apiKey: apiKey)
        let (data, response) = try await session.data(for: request)
        try Self.check(response: response, data: data)
        return try Self.parseModels(data: data, provider: provider)
    }

    public func stream(
        request: ChatCompletionRequest,
        provider: ProviderKind,
        apiKey: String,
        sessionID: String?
    ) -> AsyncThrowingStream<DeltaChunk, Error> {
        let urlRequest = makeChatRequest(request, provider: provider, apiKey: apiKey, sessionID: sessionID)
        let session = self.session
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: urlRequest)
                    guard let http = response as? HTTPURLResponse else {
                        throw ProviderError.streamError("Neplatná odpověď serveru.")
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        // Tělo chybové odpovědi přečteme celé.
                        var data = Data()
                        for try await byte in bytes { data.append(byte) }
                        throw Self.httpError(status: http.statusCode, data: data)
                    }
                    var parser = SSEParser()
                    for try await byte in bytes {
                        if Task.isCancelled { break }
                        for payload in parser.feed([byte]) {
                            guard let chunk = DeltaChunk.parse(payload: payload) else { continue }
                            if let message = chunk.errorMessage {
                                throw ProviderError.streamError(message)
                            }
                            continuation.yield(chunk)
                            if chunk.isDone { break }
                        }
                        if Task.isCancelled { break }
                    }
                    for payload in parser.finish() {
                        if let chunk = DeltaChunk.parse(payload: payload) {
                            continuation.yield(chunk)
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch let error as ProviderError {
                    continuation.finish(throwing: error)
                } catch {
                    if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public static func parseModels(data: Data, provider: ProviderKind = .openRouter) throws -> [AIModel] {
        do {
            let root = try JSONDecoder().decode(JSONValue.self, from: data)
            guard let rawModels = root["data"]?.arrayValue else {
                throw ProviderError.decoding("Chybí seznam modelů.")
            }
            var models: [AIModel] = []
            for raw in rawModels {
                guard let id = raw["id"]?.stringValue else { continue }
                // OpenCode Go vrací i rozhodovací a embedding modely – chat umí jen textové.
                if provider == .openCodeGo {
                    let type = raw["type"]?.stringValue
                    guard type == nil || type == "chat" else { continue }
                }
                let name = raw["name"]?.stringValue ?? provider.staticModel(id: id)?.name
                models.append(AIModel(
                    id: id,
                    name: name,
                    reasoningEfforts: reasoningEfforts(from: raw, provider: provider)
                ))
            }
            return models
        } catch let error as ProviderError {
            throw error
        } catch {
            throw ProviderError.decoding(error.localizedDescription)
        }
    }

    /// Podporované úrovně effortu z metadat modelu (OpenRouter i OpenCode Go je uvádějí v seznamu modelů).
    private static func reasoningEfforts(from model: JSONValue, provider: ProviderKind) -> [ReasoningEffort]? {
        switch provider {
        case .openCodeGo:
            guard let reasoning = model["capabilities"]?["reasoning"],
                  reasoning["supported"]?.boolValue == true else { return nil }
            var efforts = parseEfforts(reasoning["effort"])
            if reasoning["toggle"]?.boolValue == true, !efforts.contains(.none) {
                efforts.insert(.none, at: 0)
            }
            return efforts.isEmpty ? nil : efforts
        case .openRouter:
            guard let reasoning = model["reasoning"], case .object = reasoning else { return nil }
            let mandatory = reasoning["mandatory"]?.boolValue == true
            guard let supported = reasoning["supported_efforts"] else { return nil }
            var efforts: [ReasoningEffort]
            if case .null = supported {
                // null = přijímá všechny úrovně; u povinného přemýšlení nejde vypnout.
                efforts = ReasoningEffort.allCases.filter { !(mandatory && $0 == .none) }
            } else {
                efforts = parseEfforts(supported)
                if mandatory { efforts.removeAll { $0 == .none } }
            }
            return efforts.isEmpty ? nil : efforts
        case .deepSeek:
            // DeepSeek API neposílá efforty v seznamu modelů – doplníme je podle známého ID.
            guard let id = model["id"]?.stringValue else { return nil }
            return provider.staticModel(id: id)?.reasoningEfforts
        }
    }

    private static func parseEfforts(_ value: JSONValue?) -> [ReasoningEffort] {
        guard let array = value?.arrayValue else { return [] }
        var found: Set<ReasoningEffort> = []
        for item in array {
            guard let raw = item.stringValue, let effort = ReasoningEffort(rawValue: raw) else { continue }
            found.insert(effort)
        }
        return ReasoningEffort.allCases.filter { found.contains($0) }
    }

    public static func httpError(status: Int, data: Data) -> ProviderError {
        var message: String?
        if let json = try? JSONDecoder().decode(JSONValue.self, from: data) {
            message = json["error"]?["message"]?.stringValue ?? json["message"]?.stringValue
        }
        return .http(status: status, message: message)
    }

    static func check(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            throw httpError(status: http.statusCode, data: data)
        }
    }
}
