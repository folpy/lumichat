import Foundation

/// Výsledek volání nástroje: text pro model a volitelné obrázky
/// (např. screenshot z Chrome MCP – model ho dostane jako skutečný obrázek, ne base64 text).
public struct ToolResult: Sendable, Equatable {
    public var text: String
    public var images: [APIImageAttachment]

    public init(text: String, images: [APIImageAttachment] = []) {
        self.text = text
        self.images = images
    }

    public static func textOnly(_ text: String) -> ToolResult { ToolResult(text: text) }
}

/// Provedení volání nástroje (typicky MCP). Jádro nezná konkrétní implementaci.
public protocol ToolExecuting: Sendable {
    func availableTools() async -> [ChatToolDefinition]
    func execute(_ call: ToolCall) async throws -> ToolResult
}

public enum EngineEvent: Sendable, Equatable {
    case contentDelta(String)
    case reasoningDelta(String)
    /// Asistent dokončil jednu zprávu (může obsahovat volání nástrojů).
    case assistantMessage(content: String, reasoning: String, toolCalls: [ToolCall])
    case toolExecuted(call: ToolCall, result: ToolResult)
    case toolDenied(call: ToolCall)
    case finished
}

/// Smyčka: model → (případně) volání nástrojů → model … dokud model nevrátí text bez tool calls.
/// Schvalování volání řeší closure (UI ukáže dialog / zapamatuje volbu „vždy povolit“).
public struct ChatEngine: Sendable {
    public var streamer: any CompletionStreaming
    public var tools: (any ToolExecuting)?
    public var approval: @Sendable (ToolCall) async -> Bool
    public var maxToolIterations: Int

    public init(
        streamer: any CompletionStreaming,
        tools: (any ToolExecuting)? = nil,
        approval: @escaping @Sendable (ToolCall) async -> Bool = { _ in true },
        maxToolIterations: Int = 30
    ) {
        self.streamer = streamer
        self.tools = tools
        self.approval = approval
        self.maxToolIterations = maxToolIterations
    }

    public func run(
        messages: [APIMessage],
        provider: ProviderKind,
        model: String,
        apiKey: String,
        temperature: Double? = nil,
        reasoningEffort: ReasoningEffort? = nil,
        sessionID: String? = nil
    ) -> AsyncThrowingStream<EngineEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var apiMessages = messages
                    let toolDefinitions = await tools?.availableTools()
                    var iteration = 0
                    while true {
                        iteration += 1
                        // Po zastavení už neposílat další požadavek – historie by měla
                        // nedokončené tool_calls bez výsledků a poskytovatel ji odmítne (400).
                        if Task.isCancelled { break }
                        let request = ChatCompletionRequest(
                            model: model,
                            messages: apiMessages,
                            stream: true,
                            temperature: temperature,
                            reasoningEffort: reasoningEffort,
                            tools: toolDefinitions
                        )
                        var assembler = StreamAssembler()
                        for try await chunk in streamer.stream(request: request, provider: provider, apiKey: apiKey, sessionID: sessionID) {
                            if Task.isCancelled { break }
                            if let message = chunk.errorMessage {
                                throw ProviderError.streamError(message)
                            }
                            assembler.apply(chunk)
                            if !chunk.content.isEmpty {
                                continuation.yield(.contentDelta(chunk.content))
                            }
                            if !chunk.reasoning.isEmpty {
                                continuation.yield(.reasoningDelta(chunk.reasoning))
                            }
                            if chunk.isDone { break }
                        }
                        let toolCalls = assembler.toolCalls
                        continuation.yield(.assistantMessage(
                            content: assembler.content,
                            reasoning: assembler.reasoning,
                            toolCalls: toolCalls
                        ))
                        apiMessages.append(APIMessage(
                            role: .assistant,
                            content: assembler.content,
                            reasoningContent: assembler.reasoning.isEmpty ? nil : assembler.reasoning,
                            toolCalls: toolCalls.isEmpty ? nil : toolCalls
                        ))

                        guard !toolCalls.isEmpty else { break }
                        guard let tools else {
                            throw ProviderError.streamError("Model požaduje nástroje, ale nejsou nakonfigurované žádné MCP servery.")
                        }
                        if iteration > maxToolIterations {
                            throw ProviderError.streamError("Agent udělal za sebou už moc kroků (\(maxToolIterations)) a zastavil se, ať se nezacyklí. Napiš „pokračuj“ a bude pokračovat tam, kde skončil.")
                        }

                        for call in toolCalls {
                            if Task.isCancelled { break }
                            let approved = await approval(call)
                            if approved {
                                do {
                                    let rawResult = try await tools.execute(call)
                                    // DeepSeek obrázky nepřijímá – screenshot by další požadavek shodil chybou.
                                    let result = provider == .deepSeek && !rawResult.images.isEmpty
                                        ? ToolResult(
                                            text: rawResult.text + "\n[Obrázek z nástroje \(call.name) – tento poskytovatel obrázky nepřijímá, takže se neposlal.]",
                                            images: []
                                        )
                                        : rawResult
                                    continuation.yield(.toolExecuted(call: call, result: result))
                                    apiMessages.append(APIMessage(
                                        role: .tool,
                                        content: result.text,
                                        toolCallId: call.id,
                                        imageAttachments: result.images
                                    ))
                                } catch {
                                    let result = ToolResult.textOnly("Chyba nástroje \(call.name): \(error.localizedDescription)")
                                    continuation.yield(.toolExecuted(call: call, result: result))
                                    apiMessages.append(APIMessage(role: .tool, content: result.text, toolCallId: call.id))
                                }
                            } else {
                                continuation.yield(.toolDenied(call: call))
                                apiMessages.append(APIMessage(
                                    role: .tool,
                                    content: "Uživatel zamítl volání nástroje \(call.name).",
                                    toolCallId: call.id
                                ))
                            }
                        }
                    }
                    continuation.yield(.finished)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    if Task.isCancelled {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
