import Foundation
#if canImport(LumichatCore)
@testable import LumichatCore
#endif
// Lokální runner (run_tests.sh) kompiluje jádro i testy do jednoho modulu přes swiftc,
// takže typy jsou dostupné bez importu. Ve SwiftPM/Xcode se importuje modul jádra.

public struct TestResult: Sendable {
    public var name: String
    public var failures: [String]
}

private struct Checker {
    var failures: [String] = []
    mutating func expect(_ condition: Bool, _ message: String) {
        if !condition { failures.append(message) }
    }
    mutating func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
        if actual != expected { failures.append("\(message) (očekáváno: \(expected), skutečnost: \(actual))") }
    }
}

// MARK: - Mocky

private final class MockStreamer: CompletionStreaming, @unchecked Sendable {
    private let rounds: [[DeltaChunk]]
    private let lock = NSLock()
    private var index = 0
    private(set) var requests: [ChatCompletionRequest] = []
    private(set) var sessionIDs: [String?] = []

    init(rounds: [[DeltaChunk]]) { self.rounds = rounds }

    func stream(request: ChatCompletionRequest, provider: ProviderKind, apiKey: String, sessionID: String?) -> AsyncThrowingStream<DeltaChunk, Error> {
        lock.lock()
        requests.append(request)
        sessionIDs.append(sessionID)
        let round = rounds[min(index, rounds.count - 1)]
        index += 1
        lock.unlock()
        return AsyncThrowingStream { continuation in
            for chunk in round { continuation.yield(chunk) }
            continuation.finish()
        }
    }

    var requestCount: Int {
        lock.lock(); defer { lock.unlock() }
        return requests.count
    }
}

private final class MockTools: ToolExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [ToolCall] = []

    func availableTools() async -> [ChatToolDefinition] {
        [ChatToolDefinition(
            name: "echo",
            description: "Echo",
            parameters: .object(["type": .string("object"), "properties": .object([:])])
        )]
    }

    func execute(_ call: ToolCall) async throws -> ToolResult {
        lock.lock(); calls.append(call); lock.unlock()
        let args = JSONValue(jsonString: call.arguments)
        return .textOnly("echo:\(args?["text"]?.stringValue ?? "")")
    }
}

private func textChunk(_ text: String) -> DeltaChunk {
    var chunk = DeltaChunk(); chunk.content = text; return chunk
}

private func toolChunk() -> DeltaChunk {
    var chunk = DeltaChunk()
    chunk.toolCallFragments = [
        ToolCallFragment(index: 0, id: "call_1", name: "echo", argumentsDelta: "{\"text\":"),
        ToolCallFragment(index: 0, argumentsDelta: "\"ahoj\"}"),
    ]
    return chunk
}

// MARK: - Testy

public enum TestCases {
    public static func runAll() async -> [TestResult] {
        var results: [TestResult] = []
        results.append(testSSEParser())
        results.append(testDeltaParsing())
        results.append(testStreamAssembler())
        results.append(testProviderRequests())
        results.append(await testModelsDecoding())
        results.append(await testEnginePlainText())
        results.append(await testEngineToolLoop())
        results.append(await testEngineToolDenied())
        results.append(testMarkdown())
        results.append(testMCPConfig())
        results.append(testMCPToolsParsing())
        results.append(testMCPCallResultParsing())
        results.append(testConversationStore())
        results.append(await testLiveMCPServer())
        results.append(await testLiveMCPRemoteServer())
        results.append(await testMCPConcurrentStart())
        results.append(await testMCPDuplicateServerNames())
        results.append(await testWebTools())
        results.append(testMultimodalEncoding())
        results.append(testAttachmentStore())
        results.append(await testFileTools())
        results.append(await testQuestionTool())
        results.append(testToolSequenceNormalizer())
        results.append(testToolImageDisplayNormalizer())
        results.append(testToolResultSummary())
        results.append(testSystemPromptComposer())
        results.append(await testCompositeExecutor())
        results.append(testMarkdownExport())
        results.append(testTitleGeneration())
        results.append(testSidebarGrouping())
        results.append(testXLSXExtraction())
        results.append(testTextFileDecoder())
        return results
    }

    static func testSSEParser() -> TestResult {
        var checker = Checker()
        var parser = SSEParser()
        let payload = "data: {\"a\":1}\r\n\nevent: ping\ndata: [DONE]\ndata: {\"b\":2"
        var collected: [String] = []
        // Krm po malých kouscích – simulace libovolného dělení sítí.
        var bytes = Array(payload.utf8)
        while !bytes.isEmpty {
            let take = min(7, bytes.count)
            collected += parser.feed(Array(bytes.prefix(take)))
            bytes.removeFirst(take)
        }
        checker.expectEqual(collected, ["{\"a\":1}", "[DONE]"], "SSE payloady z chunků (nedokončený řádek čeká)")
        let rest = parser.feed(Array("}\n".utf8))
        checker.expectEqual(rest, ["{\"b\":2}"], "SSE dokončí rozdělený řádek po doplnění zbytku")
        return TestResult(name: "SSEParser dělí stream na payloady", failures: checker.failures)
    }

    static func testDeltaParsing() -> TestResult {
        var checker = Checker()
        let deepseek = DeltaChunk.parse(payload: "{\"choices\":[{\"delta\":{\"content\":\"Ahoj\",\"reasoning_content\":\"přemýšlím\"}}]}")
        checker.expectEqual(deepseek?.content, "Ahoj", "DeepSeek content")
        checker.expectEqual(deepseek?.reasoning, "přemýšlím", "DeepSeek reasoning_content")

        let openRouter = DeltaChunk.parse(payload: "{\"choices\":[{\"delta\":{\"reasoning\":\"hmm\",\"tool_calls\":[{\"index\":0,\"id\":\"c1\",\"function\":{\"name\":\"echo\",\"arguments\":\"{}\"}}]}}]}")
        checker.expectEqual(openRouter?.reasoning, "hmm", "OpenRouter reasoning")
        checker.expectEqual(openRouter?.toolCallFragments.first?.id, "c1", "tool call id")

        checker.expectEqual(DeltaChunk.parse(payload: "[DONE]")?.isDone, true, "[DONE] příznak")
        checker.expectEqual(DeltaChunk.parse(payload: "{\"error\":{\"message\":\"boom\"}}")?.errorMessage, "boom", "chybová zpráva ve streamu")
        return TestResult(name: "DeltaChunk parsuje obsah/reasoning/tooly/chyby", failures: checker.failures)
    }

    static func testStreamAssembler() -> TestResult {
        var checker = Checker()
        var assembler = StreamAssembler()
        assembler.apply(textChunk("Ahoj "))
        let fragment1 = DeltaChunk.parse(payload: "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":1,\"id\":\"b\",\"function\":{\"name\":\"nástroj2\",\"arguments\":\"{\"}}]}}]}")!
        let fragment0 = DeltaChunk.parse(payload: "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"a\",\"function\":{\"name\":\"nástroj1\",\"arguments\":\"{}\"}}]}}]}")!
        assembler.apply(fragment1)
        assembler.apply(fragment0)
        assembler.apply(DeltaChunk.parse(payload: "{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":1,\"function\":{\"arguments\":\"}\"}}]}}]}")!)
        checker.expectEqual(assembler.content, "Ahoj ", "obsah assembleru")
        checker.expectEqual(assembler.toolCalls.map(\.name), ["nástroj1", "nástroj2"], "tool calls seřazené dle indexu")
        checker.expectEqual(assembler.toolCalls.last?.arguments, "{}", "argumenty složené z fragmentů")
        return TestResult(name: "StreamAssembler skládá tool calls dle indexu", failures: checker.failures)
    }

    static func testProviderRequests() -> TestResult {
        var checker = Checker()
        let provider = OpenAICompatibleProvider()
        let request = ChatCompletionRequest(
            model: "deepseek-chat",
            messages: [APIMessage(role: .user, content: "Ahoj")],
            temperature: 0.5,
            reasoningEffort: .high,
            tools: [ChatToolDefinition(name: "echo", parameters: .object(["type": .string("object")]))]
        )
        let urlRequest = provider.makeChatRequest(request, provider: .deepSeek, apiKey: "sk-test")
        checker.expectEqual(urlRequest.url?.absoluteString, "https://api.deepseek.com/chat/completions", "DeepSeek URL")
        checker.expectEqual(urlRequest.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test", "auth hlavička")
        let body = urlRequest.httpBody.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        checker.expectEqual(body?["model"]?.stringValue, "deepseek-chat", "model v body")
        checker.expectEqual(body?["stream"], .bool(true), "stream=true")
        checker.expectEqual(body?["temperature"]?.numberValue, 0.5, "teplota")
        checker.expectEqual(body?["reasoning_effort"]?.stringValue, "high", "reasoning_effort v body")
        checker.expectEqual(body?["tools"]?.arrayValue?.first?["function"]?["name"]?.stringValue, "echo", "nástroj ve formátu function")
        checker.expectEqual(body?["tool_choice"]?.stringValue, "auto", "tool_choice")
        let plainRequest = ChatCompletionRequest(model: "m", messages: [], temperature: 0.5)
        let plainBody = (try? JSONEncoder().encode(plainRequest)).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        checker.expect(plainBody?["reasoning_effort"] == nil, "bez zvoleného effortu se reasoning_effort neposílá")

        let orRequest = provider.makeChatRequest(request, provider: .openRouter, apiKey: "k")
        checker.expectEqual(orRequest.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions", "OpenRouter URL")
        checker.expect(orRequest.value(forHTTPHeaderField: "x-opencode-session") == nil, "OpenRouter neposílá OpenCode session")
        checker.expect(orRequest.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Lumichat/") == true, "User-Agent Lumichat")

        let goRequest = provider.makeChatRequest(request, provider: .openCodeGo, apiKey: "oc_sk_test", sessionID: "ses-123")
        checker.expectEqual(goRequest.url?.absoluteString, "https://opencode.ai/inference/go/openai/v1/chat/completions", "OpenCode Go URL")
        checker.expectEqual(goRequest.value(forHTTPHeaderField: "Authorization"), "Bearer oc_sk_test", "OpenCode Go auth")
        checker.expectEqual(goRequest.value(forHTTPHeaderField: "x-opencode-session"), "ses-123", "OpenCode Go session hlavička")
        checker.expect(goRequest.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Lumichat/") == true, "OpenCode Go User-Agent")
        let goModelsRequest = provider.makeModelsRequest(provider: .openCodeGo, apiKey: "oc_sk_test")
        checker.expectEqual(goModelsRequest.url?.absoluteString, "https://opencode.ai/inference/go/v1/models", "OpenCode Go URL seznamu modelů")

        // Kódování tool_calls u asistentovy zprávy
        let assistant = APIMessage(role: .assistant, toolCalls: [ToolCall(id: "c1", name: "echo", arguments: "{\"text\":\"x\"}")])
        let encoded = try? JSONEncoder().encode(assistant)
        let decoded = encoded.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        checker.expectEqual(decoded?["tool_calls"]?.arrayValue?.first?["function"]?["name"]?.stringValue, "echo", "tool_calls encoding")
        checker.expectEqual(decoded?["tool_calls"]?.arrayValue?.first?["id"]?.stringValue, "c1", "tool_calls id")
        return TestResult(name: "Provider sestaví správné URLRequesty pro oba poskytovatele", failures: checker.failures)
    }

    static func testModelsDecoding() async -> TestResult {
        var checker = Checker()
        let json = "{\"data\":[{\"id\":\"anthropic/claude-sonnet-4\",\"name\":\"Claude Sonnet 4\"},{\"id\":\"openai/gpt-4o-mini\",\"reasoning\":{\"mandatory\":false,\"supported_efforts\":[\"high\",\"low\",\"none\"]}},{\"id\":\"openai/o3\",\"reasoning\":{\"mandatory\":true,\"supported_efforts\":[\"high\",\"medium\",\"none\"]}},{\"id\":\"openrouter/auto\",\"reasoning\":{\"mandatory\":false,\"supported_efforts\":null}}]}"
        let models = try? OpenAICompatibleProvider.parseModels(data: Data(json.utf8))
        checker.expectEqual(models?.map(\.id), ["anthropic/claude-sonnet-4", "openai/gpt-4o-mini", "openai/o3", "openrouter/auto"], "OpenRouter modely")
        checker.expectEqual(models?.first?.name, "Claude Sonnet 4", "název modelu")
        checker.expectEqual(models?[1].reasoningEfforts, [.none, .low, .high], "OpenRouter podporované efforty seřazené")
        checker.expectEqual(models?[2].reasoningEfforts, [.medium, .high], "povinné přemýšlení bez none")
        checker.expectEqual(models?[3].reasoningEfforts, ReasoningEffort.allCases, "null supported_efforts = všechny úrovně")
        checker.expectEqual(models?.first?.reasoningEfforts, nil, "model bez metadat effortů")
        let oldCached = try? JSONDecoder().decode(AIModel.self, from: Data("{\"id\":\"m\",\"name\":\"M\"}".utf8))
        checker.expectEqual(oldCached?.reasoningEfforts, nil, "stará cache modelů bez effortů se dekóduje")

        let deepseekJSON = "{\"object\":\"list\",\"data\":[{\"id\":\"deepseek-chat\",\"object\":\"model\",\"owned_by\":\"deepseek\"},{\"id\":\"deepseek-reasoner\",\"object\":\"model\",\"owned_by\":\"deepseek\"},{\"id\":\"deepseek-v4\",\"object\":\"model\",\"owned_by\":\"deepseek\"}]}"
        let deepseek = try? OpenAICompatibleProvider.parseModels(data: Data(deepseekJSON.utf8), provider: .deepSeek)
        checker.expectEqual(deepseek?.map(\.id), ["deepseek-chat", "deepseek-reasoner", "deepseek-v4"], "DeepSeek modely z API")
        checker.expectEqual(deepseek?.first?.name, "DeepSeek Chat (V3)", "známý název DeepSeek modelu")
        checker.expectEqual(deepseek?.first?.reasoningEfforts, [.none, .low, .high, .max], "DeepSeek podporované efforty")
        checker.expectEqual(deepseek?[2].reasoningEfforts, nil, "neznámý DeepSeek model bez effortů")
        checker.expect(ProviderKind.deepSeek.hasDynamicModels, "DeepSeek načítá modely z API")

        let goJSON = """
        {"object":"list","data":[
          {"id":"kimi-k3","name":"Kimi K3","type":"chat","capabilities":{"reasoning":{"supported":true,"effort":["low","max"]}},"api":{"chat-completions":{}}},
          {"id":"gpt-6-luna","name":"GPT-6 Luna","type":"chat","capabilities":{"reasoning":{"supported":true,"toggle":true,"effort":["low","medium"]}},"api":{"responses":{}}},
          {"id":"jev-1.14","name":"Jev 1.14","type":"decision","api":{"systemone":{}}},
          {"id":"text-embedding-3-small","name":"Embedding","type":"embedding","api":{"embeddings":{}}}
        ]}
        """
        let goModels = try? OpenAICompatibleProvider.parseModels(data: Data(goJSON.utf8), provider: .openCodeGo)
        checker.expectEqual(goModels?.map(\.id), ["kimi-k3", "gpt-6-luna"], "OpenCode Go jen chat modely")
        checker.expectEqual(goModels?.first?.name, "Kimi K3", "název OpenCode Go modelu")
        checker.expectEqual(goModels?.first?.reasoningEfforts, [.low, .max], "OpenCode Go efforty modelu")
        checker.expectEqual(goModels?[1].reasoningEfforts, [.none, .low, .medium], "OpenCode Go toggle přidá none")

        let error = OpenAICompatibleProvider.httpError(status: 401, data: Data("{\"error\":{\"message\":\"bad key\"}}".utf8))
        checker.expect(error.localizedDescription.contains("bad key"), "HTTP chyba obsahuje zprávu serveru: \(error.localizedDescription)")
        return TestResult(name: "Modely se dekódují, DeepSeek načítá seznam z API", failures: checker.failures)
    }

    static func testEnginePlainText() async -> TestResult {
        var checker = Checker()
        let streamer = MockStreamer(rounds: [[textChunk("Ahoj"), textChunk(" světe!")]])
        let engine = ChatEngine(streamer: streamer)
        var events: [EngineEvent] = []
        do {
            for try await event in engine.run(messages: [APIMessage(role: .user, content: "Čau")], provider: .deepSeek, model: "deepseek-chat", apiKey: "k", reasoningEffort: .max, sessionID: "ses-123") {
                events.append(event)
            }
        } catch {
            checker.expect(false, "Neočekávaná chyba: \(error.localizedDescription)")
        }
        checker.expectEqual(streamer.requestCount, 1, "jedno volání modelu")
        checker.expectEqual(streamer.requests.first?.reasoningEffort, .max, "reasoning effort předaný streameru")
        checker.expectEqual(streamer.sessionIDs, ["ses-123"], "session ID předané streameru")
        let deltas = events.compactMap { event -> String? in
            if case .contentDelta(let text) = event { return text }
            return nil
        }
        checker.expectEqual(deltas.joined(), "Ahoj světe!", "streamované delty")
        checker.expect(events.contains(.finished), "událost finished")
        return TestResult(name: "ChatEngine streamuje prostý text", failures: checker.failures)
    }

    static func testEngineToolLoop() async -> TestResult {
        var checker = Checker()
        let streamer = MockStreamer(rounds: [[toolChunk()], [textChunk("Výsledek: echo:ahoj")]])
        let tools = MockTools()
        let engine = ChatEngine(streamer: streamer, tools: tools, approval: { _ in true })
        var events: [EngineEvent] = []
        do {
            for try await event in engine.run(messages: [APIMessage(role: .user, content: "Zavolej echo")], provider: .openRouter, model: "m", apiKey: "k") {
                events.append(event)
            }
        } catch {
            checker.expect(false, "Neočekávaná chyba: \(error.localizedDescription)")
        }
        checker.expectEqual(streamer.requestCount, 2, "model volán dvakrát (tool + odpověď)")
        checker.expectEqual(tools.calls.first?.name, "echo", "nástroj zavolán")
        checker.expectEqual(tools.calls.first?.arguments, "{\"text\":\"ahoj\"}", "argumenty nástroje")
        let executed = events.contains { event in
            if case .toolExecuted(let call, let result) = event { return call.name == "echo" && result.text == "echo:ahoj" }
            return false
        }
        checker.expect(executed, "událost toolExecuted s výsledkem")
        // Druhý request musí obsahovat tool zprávu s výsledkem
        let toolResult = streamer.requests.last?.messages.last { $0.role == .tool }?.content
        checker.expectEqual(toolResult, "echo:ahoj", "tool výsledek v druhém requestu")
        checker.expect(streamer.requests.first?.tools?.first?.name == "echo", "nástroje v prvním requestu")
        return TestResult(name: "ChatEngine provede tool loop (model→nástroj→model)", failures: checker.failures)
    }

    static func testEngineToolDenied() async -> TestResult {
        var checker = Checker()
        let streamer = MockStreamer(rounds: [[toolChunk()], [textChunk("Dobře, bez nástroje.")]])
        let tools = MockTools()
        let engine = ChatEngine(streamer: streamer, tools: tools, approval: { _ in false })
        var events: [EngineEvent] = []
        do {
            for try await event in engine.run(messages: [APIMessage(role: .user, content: "Zavolej")], provider: .openRouter, model: "m", apiKey: "k") {
                events.append(event)
            }
        } catch {
            checker.expect(false, "Neočekávaná chyba: \(error.localizedDescription)")
        }
        checker.expect(tools.calls.isEmpty, "zamítnutý nástroj se neprovedl")
        checker.expect(events.contains { if case .toolDenied = $0 { return true }; return false }, "událost toolDenied")
        let toolResult = streamer.requests.last?.messages.last { $0.role == .tool }?.content ?? ""
        checker.expect(toolResult.contains("zamítl"), "zamítnutí předáno modelu (skutečnost: \(toolResult))")
        return TestResult(name: "ChatEngine předá zamítnutí nástroje modelu", failures: checker.failures)
    }

    static func testMarkdown() -> TestResult {
        var checker = Checker()
        let md = """
        # Titulek

        První řádek
        druhý řádek.

        - položka jedna
        - položka dvě

        1. první
        2. druhá

        > citace

        ```swift
        let x = 1
        ```

        | Doprava | Převod | Dobírka |
        |---|---|---:|
        | Osobní odběr | zdarma | zdarma |
        | Česká pošta / Balíkovna | 100 Kč | 120 Kč |
        | PPL | 100 Kč | 120 Kč |

        ---
        """
        let blocks = MarkdownParser.parse(md)
        checker.expectEqual(blocks.first, .heading(level: 1, text: "Titulek"), "nadpis")
        checker.expect(blocks.contains(.paragraph("První řádek\ndruhý řádek.")), "odstavec spojený ze dvou řádků")
        checker.expectEqual(blocks.filter { if case .listItem = $0 { return true }; return false }.count, 2, "dvě položky seznamu")
        checker.expectEqual(blocks.filter { if case .orderedItem = $0 { return true }; return false }.count, 2, "dvě číslované položky")
        checker.expect(blocks.contains(.blockquote("citace")), "citace")
        // Víceřádková citace s prázdným řádkem a odrážkami je jeden blok.
        checker.expectEqual(
            MarkdownParser.parse("> první odstavec\n>\n> • bod jedna\n> • bod dvě"),
            [.blockquote("první odstavec\n\n• bod jedna\n• bod dvě")],
            "souvislá citace je jeden blok"
        )
        checker.expect(blocks.contains(.code(language: "swift", code: "let x = 1")), "kódový blok")
        checker.expect(blocks.contains(.thematicBreak), "oddělovač")
        checker.expect(blocks.contains(.table(
            headers: ["Doprava", "Převod", "Dobírka"],
            alignments: [.left, .left, .right],
            rows: [
                ["Osobní odběr", "zdarma", "zdarma"],
                ["Česká pošta / Balíkovna", "100 Kč", "120 Kč"],
                ["PPL", "100 Kč", "120 Kč"],
            ]
        )), "tabulka z cen dopravy včetně zarovnání ---: vpravo")

        // Běžný text s „|“ bez oddělovače tabulky zůstává odstavec.
        checker.expectEqual(
            MarkdownParser.parse("a | b\nběžný řádek"),
            [.paragraph("a | b\nběžný řádek")],
            "řádek s | bez oddělovače není tabulka"
        )
        // Tabulka bez krajních „|“, s escapovaným „\|“ a chybějící buňkou.
        checker.expectEqual(
            MarkdownParser.parse("A | B | C\n:-- | :-: | ---:\nx \\| y | 1\n| 2 | 3 | 4 | 5 |"),
            [.table(
                headers: ["A", "B", "C"],
                alignments: [.left, .center, .right],
                rows: [["x | y", "1", ""], ["2", "3", "4"]]
            )],
            "tabulka bez krajních | – escapování a doplnění/ořez řádků"
        )
        return TestResult(name: "MarkdownParser rozloží bloky", failures: checker.failures)
    }

    static func testMCPConfig() -> TestResult {
        var checker = Checker()
        let own = "{\"servers\":[{\"name\":\"echo\",\"command\":\"python3\",\"args\":[\"s.py\"],\"env\":{\"K\":\"V\"},\"enabled\":true}]}"
        let decodedOwn = try? JSONDecoder().decode(MCPConfigFile.self, from: Data(own.utf8))
        checker.expectEqual(decodedOwn?.servers.first?.name, "echo", "vlastní formát – název")
        checker.expectEqual(decodedOwn?.servers.first?.env["K"], "V", "vlastní formát – env")

        let claude = "{\"mcpServers\":{\"echo\":{\"command\":\"python3\",\"args\":[\"s.py\"],\"env\":{\"K\":\"V\"}}}}"
        let decodedClaude = try? JSONDecoder().decode(MCPConfigFile.self, from: Data(claude.utf8))
        checker.expectEqual(decodedClaude?.servers.first?.command, "python3", "Claude formát – command")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-test-\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent("mcp.json")
        let config = MCPConfigFile(servers: [MCPServerConfig(name: "echo", command: "python3", args: ["s.py"])])
        try? config.save(to: url)
        checker.expectEqual(MCPConfigFile.load(from: url, chromeDevToolsAvailable: false), config, "MCP config round-trip na disk")

        // Bez souboru se nabídne přednastavený Chrome DevTools MCP (chat pak umí prohlížeč rovnou),
        // když ho systém detekuje; bez detekce zůstane seznam prázdný.
        let missing = MCPConfigFile.load(from: dir.appendingPathComponent("zadny/mcp.json"), chromeDevToolsAvailable: true)
        checker.expectEqual(missing.servers.count, 1, "chybějící config – jeden výchozí server")
        checker.expectEqual(missing.servers.first?.isChromeDevTools, true, "výchozí server je Chrome DevTools MCP")
        checker.expectEqual(missing.servers.first?.command, "npx", "Chrome MCP běží přes npx")
        checker.expectEqual(missing.servers.first?.enabled, true, "Chrome MCP je ve výchozím stavu zapnutý")
        let missingUndetected = MCPConfigFile.load(from: dir.appendingPathComponent("zadny/mcp.json"), chromeDevToolsAvailable: false)
        checker.expectEqual(missingUndetected.servers.count, 0, "chybějící config bez detekce Chrome – žádný server")

        // Uložený vlastní server Chrome automaticky doplní, když je detekovaný –
        // a když ho uživatel výslovně odebral (příznak v configu), tak ne.
        let injected = MCPConfigFile.load(from: url, chromeDevToolsAvailable: true)
        checker.expectEqual(injected.servers.count, 2, "detekce Chrome – dosazen vedle vlastního serveru")
        checker.expectEqual(injected.servers.last?.isChromeDevTools, true, "dosazený server je Chrome DevTools MCP")
        let removedURL = dir.appendingPathComponent("removed/mcp.json")
        let removedConfig = MCPConfigFile(servers: [config.servers[0]], chromeDevToolsRemoved: true)
        try? removedConfig.save(to: removedURL)
        checker.expectEqual(MCPConfigFile.load(from: removedURL, chromeDevToolsAvailable: false), removedConfig, "příznak odebraného Chrome – round-trip na disk")
        let loadedRemoved = MCPConfigFile.load(from: removedURL, chromeDevToolsAvailable: true)
        checker.expectEqual(loadedRemoved.servers.count, 1, "odebraný Chrome se po detekci sám nedosadí")
        checker.expect(!loadedRemoved.servers.contains(where: \.isChromeDevTools), "odebraný Chrome v seznamu chybí")

        // Duplicitní jména ani ID ze souboru nesmí rozbít párování serverů.
        let fixedID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let duplicatedURL = dir.appendingPathComponent("duplicates/mcp.json")
        try? MCPConfigFile(servers: [
            MCPServerConfig(id: fixedID, name: "echo", command: "python3"),
            MCPServerConfig(id: fixedID, name: "echo", command: "python3"),
        ]).save(to: duplicatedURL)
        let loadedDuplicated = MCPConfigFile.load(from: duplicatedURL, chromeDevToolsAvailable: false)
        checker.expectEqual(loadedDuplicated.servers.map(\.name), ["echo", "echo-2"], "duplicitní jména se při načtení rozliší")
        checker.expectEqual(Set(loadedDuplicated.servers.map(\.id)).count, 2, "duplicitní ID se při načtení nahradí")

        checker.expectEqual(MCPConfigFile.uniqueServerName(base: "nový-server", existingNames: []), "nový-server", "jedinečné jméno – základ")
        checker.expectEqual(
            MCPConfigFile.uniqueServerName(base: "nový-server", existingNames: ["nový-server", "nový-server-2"]),
            "nový-server-3",
            "jedinečné jméno – další volná přípona"
        )

        // Detekce nainstalovaného Chrome podle známých umístění aplikace.
        let fakeChromeURL = dir.appendingPathComponent("fake-home/Applications/Google Chrome.app", isDirectory: true)
        try? FileManager.default.createDirectory(at: fakeChromeURL, withIntermediateDirectories: true)
        checker.expect(MCPConfigFile.isChromeInstalled(at: [fakeChromeURL]), "detekce Chrome – nalezen v kandidátní cestě")
        checker.expect(!MCPConfigFile.isChromeInstalled(at: [dir.appendingPathComponent("nikde/Google Chrome.app")]), "detekce Chrome – nenalezen")

        // Vzdálený server: vlastní formát s URL/tokenem i formát Claude Desktop
        // (url + hlavičky, kde se Authorization Bearer rozbalí do tokenu).
        let remoteOwn = "{\"servers\":[{\"name\":\"shopg\",\"transport\":\"http\",\"url\":\"https://example.cz/mcp\",\"token\":\"abc\",\"enabled\":true}]}"
        let decodedRemote = try? JSONDecoder().decode(MCPConfigFile.self, from: Data(remoteOwn.utf8))
        checker.expectEqual(decodedRemote?.servers.first?.isRemote, true, "vzdálený formát – transport http")
        checker.expectEqual(decodedRemote?.servers.first?.url, "https://example.cz/mcp", "vzdálený formát – URL")
        checker.expectEqual(decodedRemote?.servers.first?.token, "abc", "vzdálený formát – token")
        checker.expectEqual(decodedRemote?.servers.first?.remoteURL?.host, "example.cz", "vzdálený formát – platná URL")

        let claudeRemote = "{\"mcpServers\":{\"shopg\":{\"url\":\"https://example.cz/mcp\",\"headers\":{\"Authorization\":\"Bearer abc\",\"X-K\":\"v\"}}}}"
        let decodedClaudeRemote = try? JSONDecoder().decode(MCPConfigFile.self, from: Data(claudeRemote.utf8))
        checker.expectEqual(decodedClaudeRemote?.servers.first?.isRemote, true, "Claude vzdálený – URL odvozuje transport")
        checker.expectEqual(decodedClaudeRemote?.servers.first?.token, "abc", "Claude vzdálený – Bearer token bez předpony")
        checker.expectEqual(decodedClaudeRemote?.servers.first?.headers["X-K"], "v", "Claude vzdálený – ostatní hlavičky zůstávají")

        // Starý stdio config bez transport pole zůstává lokální; neplatná URL
        // u vzdáleného serveru se pozná podle remoteURL == nil.
        checker.expectEqual(decodedOwn?.servers.first?.transport, .stdio, "stdio config bez transport – lokální")
        checker.expectEqual(MCPServerConfig(name: "x", transport: .http, url: "notaurl").remoteURL, nil, "neplatná URL vzdáleného serveru")
        checker.expectEqual(MCPClient.bearerToken(" Bearer abc "), "abc", "token – ořez předpony Bearer")
        checker.expectEqual(MCPClient.bearerToken("abc"), "abc", "token – holá hodnota")

        // Vzdálený server přežije round-trip na disk (bez příkazu).
        let remoteConfig = MCPConfigFile(servers: [MCPServerConfig(name: "shopg", url: "https://example.cz/mcp", token: "abc", headers: ["X-K": "v"])])
        let remoteURL = dir.appendingPathComponent("remote/mcp.json")
        try? remoteConfig.save(to: remoteURL)
        checker.expectEqual(MCPConfigFile.load(from: remoteURL, chromeDevToolsAvailable: false), remoteConfig, "vzdálený MCP config round-trip na disk")

        // SSE odpověď vzdáleného serveru: dvě zprávy, třídění podle id.
        let sse = "event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}\n\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/ping\"}\n\n"
        let sseMessages = MCPClient.parseSSEMessages(sse)
        checker.expectEqual(sseMessages.count, 2, "SSE – počet zpráv")
        checker.expectEqual(sseMessages.first.map { MCPClient.isMessage($0, id: 1) }, true, "SSE – zpráva pro id 1")
        checker.expectEqual(sseMessages.first.map { MCPClient.isMessage($0, id: 2) }, false, "SSE – cizí id se nespáruje")

        // PATH pro grafické aplikace: Homebrew adresáře se doplňují před systémové PATH.
        let directories = MCPClient.pathDirectories(fromPath: "/usr/bin:/bin")
        checker.expect(directories.first == "/opt/homebrew/bin", "PATH začíná Homebrew adresářem: \(directories)")
        checker.expect(directories.contains("/usr/bin"), "PATH drží i původní systémové adresáře")
        if FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/npx") {
            checker.expectEqual(
                MCPClient.resolvedCommandURL("npx", searchDirectories: directories)?.path,
                "/opt/homebrew/bin/npx",
                "npx se najde v Homebrew, i když aplikace běží s launchd PATH"
            )
        }
        return TestResult(name: "MCPConfig dekóduje vlastní i Claude formát", failures: checker.failures)
    }

    static func testMCPToolsParsing() -> TestResult {
        var checker = Checker()
        let result = JSONValue(jsonString: "{\"tools\":[{\"name\":\"echo\",\"description\":\"Echo\",\"inputSchema\":{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"type\":\"object\",\"properties\":{\"text\":{\"$schema\":\"x\",\"type\":\"string\"}}}}]}")
        let tools = result.map { MCPClient.parseTools($0) } ?? []
        checker.expectEqual(tools.first?.name, "echo", "jméno nástroje")
        checker.expectEqual(tools.first?.inputSchema["type"]?.stringValue, "object", "schéma nástroje")
        checker.expectEqual(tools.first?.inputSchema["$schema"], nil, "$schema ze schémat se odstraňuje (Chrome MCP ho vkládá)")
        checker.expectEqual(tools.first?.inputSchema["properties"]?["text"]?["$schema"], nil, "$schema se odstraňuje i vnořeně")
        checker.expectEqual(MCPToolRegistry.exposedName(server: "můj server", tool: "echo"), "m_j_server__echo", "exponované jméno nástroje")
        checker.expectEqual(MCPToolRegistry.exposedName(server: "chrome-devtools", tool: "navigate_page"), "chrome_devtools__navigate_page", "Chrome MCP – exponované jméno nástroje")
        checker.expectEqual(MCPToolRegistry.exposedName(server: "aielder", tool: "search.web"), "aielder__search_web", "neplatné znaky v názvu MCP nástroje se nahradí")
        return TestResult(name: "MCP tools/list parsing a názvy nástrojů", failures: checker.failures)
    }

    static func testMCPCallResultParsing() -> TestResult {
        var checker = Checker()
        // Screenshot z Chrome MCP: text + image blok (base64), jak ho server skutečně vrací.
        let shot = JSONValue(jsonString: "{\"content\":[{\"type\":\"text\",\"text\":\"Took a screenshot.\"},{\"type\":\"image\",\"data\":\"QUJD\",\"mimeType\":\"image/jpeg\"}]}")
        let parsed = shot.flatMap { try? MCPClient.parseCallResult($0, toolName: "take_screenshot") }
        checker.expectEqual(parsed?.text, "Took a screenshot.", "text screenshotu")
        checker.expectEqual(parsed?.images.count, 1, "jeden obrázek ve výsledku")
        checker.expectEqual(parsed?.images.first?.mimeType, "image/jpeg", "mimeType obrázku")
        checker.expectEqual(parsed?.images.first?.base64, "QUJD", "base64 obrázku")

        // Pouze obrázek bez textu → zástupný text, obrázek nezahodit.
        let onlyImage = JSONValue(jsonString: "{\"content\":[{\"type\":\"image\",\"data\":\"R0lG\",\"mimeType\":\"image/png\"}]}")
        let parsedOnly = onlyImage.flatMap { try? MCPClient.parseCallResult($0, toolName: "take_screenshot") }
        checker.expect(!(parsedOnly?.text.isEmpty ?? true), "jen obrázek má zástupný text")
        checker.expectEqual(parsedOnly?.images.first?.mimeType, "image/png", "jen obrázek – mimeType")

        // Chybový výsledek nástroje letí jako chyba s textem serveru.
        let failed = JSONValue(jsonString: "{\"content\":[{\"type\":\"text\",\"text\":\"stránka se nenačetla\"}],\"isError\":true}")
        do {
            _ = try failed.map { try MCPClient.parseCallResult($0, toolName: "navigate_page") }
            checker.expect(false, "isError měl vyhodit chybu nástroje")
        } catch {
            checker.expect(error.localizedDescription.contains("stránka se nenačetla"), "chyba nese text serveru: \(error.localizedDescription)")
        }
        return TestResult(name: "MCP výsledek tools/call (text + obrázek, chyby)", failures: checker.failures)
    }

    static func testConversationStore() -> TestResult {
        var checker = Checker()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chat-test-\(UUID().uuidString)", isDirectory: true)
        let store = JSONConversationStore(fileURL: dir.appendingPathComponent("conversations.json"))
        var conversation = Conversation(provider: .deepSeek, model: "deepseek-chat")
        conversation.title = "Test"
        conversation.messages = [
            StoredMessage(role: .user, content: "Ahoj"),
            StoredMessage(role: .assistant, content: "", toolCalls: [ToolCall(id: "c1", name: "echo", arguments: "{\"text\":\"x\"}")]),
            StoredMessage(role: .tool, content: "echo:x", toolCallId: "c1"),
        ]
        do {
            try store.saveAll([conversation])
        } catch {
            checker.expect(false, "Uložení selhalo: \(error.localizedDescription)")
        }
        let loaded = store.loadAll()
        checker.expectEqual(loaded.count, 1, "počet konverzací po načtení")
        checker.expectEqual(loaded.first?.messages.count, 3, "počet zpráv")
        checker.expectEqual(loaded.first?.messages.last?.content, "echo:x", "tool výsledek uložen")
        checker.expectEqual(loaded.first?.messages[1].toolCalls?.first?.name, "echo", "tool call uložen")
        checker.expectEqual(store.loadAll().first?.provider, .deepSeek, "provider uložen")
        return TestResult(name: "JSON úložiště konverzací round-trip", failures: checker.failures)
    }

    static func testLiveMCPServer() async -> TestResult {
        var checker = Checker()
        // Cesta k fake serveru relativně k tomuto souboru: Tests/Support/fake_mcp_server.py
        let thisFile = URL(fileURLWithPath: #file)
        let script = thisFile
            .deletingLastPathComponent()          // LumichatTests
            .deletingLastPathComponent()          // Tests
            .appendingPathComponent("Support/fake_mcp_server.py")
        guard FileManager.default.fileExists(atPath: script.path) else {
            return TestResult(name: "Živý MCP server (fake echo)", failures: ["Chybí skript \(script.path)"])
        }
        let config = MCPServerConfig(name: "fake", command: "python3", args: [script.path])
        let client = MCPClient(config: config)
        do {
            try await client.start()
            let tools = await client.toolInfos
            checker.expectEqual(tools.map(\.name), ["echo", "echo_image"], "nástroje z živého serveru")
            let output = try await client.execute(ToolCall(id: "1", name: "echo", arguments: "{\"text\":\"ahoj\"}"))
            checker.expectEqual(output.text, "echo:ahoj", "výstup živého nástroje")
            checker.expectEqual(output.images.count, 0, "textový nástroj bez obrázků")
            let shot = try await client.execute(ToolCall(id: "2", name: "echo_image", arguments: "{}"))
            checker.expectEqual(shot.text, "tady je obrázek", "text u obrázkového nástroje")
            checker.expectEqual(shot.images.first?.mimeType, "image/png", "živý obrázkový výsledek (jako screenshot)")
        } catch {
            checker.expect(false, "Živý MCP server selhal: \(error.localizedDescription)")
        }
        await client.stop()
        return TestResult(name: "Živý MCP server přes stdio (initialize/list/call)", failures: checker.failures)
    }
    static func testLiveMCPRemoteServer() async -> TestResult {
        var checker = Checker()
        // Cesta k fake vzdálenému serveru relativně k tomuto souboru: Tests/Support/fake_mcp_http_server.py
        let thisFile = URL(fileURLWithPath: #file)
        let script = thisFile
            .deletingLastPathComponent()          // LumichatTests
            .deletingLastPathComponent()          // Tests
            .appendingPathComponent("Support/fake_mcp_http_server.py")
        guard FileManager.default.fileExists(atPath: script.path) else {
            return TestResult(name: "Živý vzdálený MCP server (fake HTTP)", failures: ["Chybí skript \(script.path)"])
        }
        // Server si sám vybere volný port a zapíše ho do souboru – počkáme na něj.
        let portFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcp-http-port-\(UUID().uuidString).txt")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script.path, portFile.path]
        do {
            try process.run()
        } catch {
            return TestResult(name: "Živý vzdálený MCP server (fake HTTP)", failures: ["Spouštění fake serveru selhalo: \(error.localizedDescription)"])
        }
        defer { process.terminate() }
        var port: Int?
        for _ in 0..<50 {
            if let text = try? String(contentsOf: portFile, encoding: .utf8),
               let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                port = value; break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard let port else {
            return TestResult(name: "Živý vzdálený MCP server (fake HTTP)", failures: ["Fake server nenapsal číslo portu"])
        }
        let endpoint = "http://127.0.0.1:\(port)/mcp"
        // Token v hlavičce, session z initialize, tools/list přes SSE odpověď,
        // tools/call přes JSON – to celé musí projít jediným klientem.
        let client = MCPClient(config: MCPServerConfig(name: "fake-remote", url: endpoint, token: "test-token"))
        do {
            try await client.start()
            checker.expectEqual(await client.toolInfos.map(\.name), ["echo"], "nástroje ze vzdáleného serveru")
            let output = try await client.execute(ToolCall(id: "1", name: "echo", arguments: "{\"text\":\"ahoj\"}"))
            checker.expectEqual(output.text, "echo:ahoj", "výstup vzdáleného nástroje")
        } catch {
            checker.expect(false, "Vzdálený MCP server selhal: \(error.localizedDescription)")
        }
        await client.stop()
        // Špatný token musí skončit chybou nesoucí HTTP status, ne tichým pádem.
        let wrongToken = MCPClient(config: MCPServerConfig(name: "fake-remote", url: endpoint, token: "wrong"))
        do {
            try await wrongToken.start()
            checker.expect(false, "Špatný token měl vyhodit chybu (HTTP 401)")
        } catch {
            checker.expect(error.localizedDescription.contains("401"), "chyba špatného tokenu nese HTTP 401: \(error.localizedDescription)")
        }
        await wrongToken.stop()
        return TestResult(name: "Živý vzdálený MCP server přes HTTP (session, SSE, token)", failures: checker.failures)
    }

    static func testMCPConcurrentStart() async -> TestResult {
        var checker = Checker()
        // Regrese: při prvním běhu chatu startují MCP servery souběžně (availableTools enginu
        // + testMCP z ChatViewModel). Druhé volání nesmí vrátit prázdné nástroje uprostřed startu,
        // jinak model pro celý běh žádné MCP nástroje (např. prohlížeč) nedostane.
        let thisFile = URL(fileURLWithPath: #file)
        let script = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Support/fake_mcp_server.py")
        guard FileManager.default.fileExists(atPath: script.path) else {
            return TestResult(name: "Souběžný start MCP (regrese prázdných nástrojů)", failures: ["Chybí skript \(script.path)"])
        }
        let config = MCPServerConfig(name: "fake", command: "python3", args: [script.path])
        let registry = MCPToolRegistry(configs: [config])
        async let started = registry.startAll()
        async let definitions = registry.availableTools()
        let startedTools = await started.flatMap { $0.tools.map(\.name) }
        let definitionNames = await definitions.map(\.name)
        checker.expect(startedTools.contains("echo"), "startAll vrátil nástroje: \(startedTools)")
        checker.expectEqual(definitionNames, ["fake__echo", "fake__echo_image"], "souběžné availableTools vrátily nástroje, ne prázdno: \(definitionNames)")
        await registry.stopAll()
        return TestResult(name: "Souběžný start MCP serverů (čeká na doběhnutí)", failures: checker.failures)
    }

    static func testMCPDuplicateServerNames() async -> TestResult {
        var checker = Checker()
        // Dva servery se stejným jménem by se v registru přepsaly a jeden by běžel sirotkem.
        let registry = MCPToolRegistry(configs: [
            MCPServerConfig(name: "echo", command: "python3", args: ["a.py"]),
            MCPServerConfig(name: "echo", command: "python3", args: ["b.py"]),
        ])
        let status = await registry.status()
        checker.expectEqual(status.map(\.server), ["echo", "echo-2"], "registr rozliší duplicitní jména serverů: \(status.map(\.server))")
        return TestResult(name: "MCP registr – duplicitní jména serverů", failures: checker.failures)
    }

    static func testWebTools() async -> TestResult {
        var checker = Checker()

        // Extrakce HTML: titulek, text bez skriptů/stylů, entity, relativní odkazy resolvované.
        let html = """
        <html><head><title> Můj &amp; test </title><style>body{color:red}</style></head>
        <body><script>tajnySkript()</script><h1>Nadpis</h1><p>První &lt;řádek&gt; a&nbsp;mezera &#8212; pomlčka.</p>
        <p>Odkaz <a href="/stranka">Doprostřed</a> a <a href="https://example.com/a">Ven</a>
        <a href="#kotva">Kotva</a> <a href="/stranka">Podruhé</a></p></body></html>
        """
        let page = WebPageExtractor.extract(html: html, baseURL: URL(string: "http://localhost:5173/app/")!)
        checker.expectEqual(page.title, "Můj & test", "titulek s entitou")
        checker.expect(page.text.contains("Nadpis"), "text obsahuje nadpis: \(page.text)")
        checker.expect(page.text.contains("První <řádek> a mezera — pomlčka."), "entity v textu: \(page.text)")
        checker.expect(!page.text.contains("tajnySkript"), "skript se do textu nedostal")
        checker.expect(!page.text.contains("color:red"), "styly se do textu nedostaly")
        checker.expectEqual(page.links.map(\.url), ["http://localhost:5173/stranka", "https://example.com/a"], "odkazy resolvované, bez kotvy a duplicit: \(page.links)")

        // Normalizace adres: localhost přes http, veřejná přes https, jen http(s) a bez přihlášení v URL.
        checker.expectEqual(try? WebURLNormalizer.normalize("localhost:5173/x").absoluteString, "http://localhost:5173/x", "localhost bez schématu -> http")
        checker.expectEqual(try? WebURLNormalizer.normalize("example.com").absoluteString, "https://example.com", "veřejná bez schématu -> https")
        checker.expectEqual(try? WebURLNormalizer.normalize("  http://127.0.0.1:3000  ").absoluteString, "http://127.0.0.1:3000", "IP localhost zachována")
        checker.expect((try? WebURLNormalizer.normalize("ftp://example.com")) == nil, "ftp odmítnuto")
        checker.expect((try? WebURLNormalizer.normalize("https://user:heslo@example.com")) == nil, "přihlašovací údaje v URL odmítnuty")
        checker.expect((try? WebURLNormalizer.normalize("http://169.254.169.254/latest")) == nil, "cloud metadata odmítnuta")
        checker.expect((try? WebURLNormalizer.normalize("")) == nil, "prázdná adresa odmítnuta")

        // Parsování argumentů inspectu: výchozí hodnoty a ořez rozsahů.
        let parsed = try? WebPageRequest.parse(arguments: "{\"url\":\"localhost:5173\",\"width\":99999,\"height\":10,\"wait_ms\":-5}", toolName: "inspect_url")
        checker.expectEqual(parsed?.url.absoluteString, "http://localhost:5173", "inspect url normalizována")
        checker.expectEqual(parsed?.width, 2560, "šířka oříznutá na maximum")
        checker.expectEqual(parsed?.height, 320, "výška oříznutá na minimum")
        checker.expectEqual(parsed?.waitMilliseconds, 0, "wait_ms oříznutý na 0")
        checker.expectEqual(parsed?.includeScreenshot, true, "screenshot výchozí zapnutý")
        checker.expect((try? WebPageRequest.parse(arguments: "{}", toolName: "inspect_url")) == nil, "chybějící url odmítnuta")

        // fetch_url s falešným fetcherem: HTML, JSON, binární odpověď a selhání sítě.
        func fakeFetcher(status: Int, contentType: String, body: String) -> WebFetchToolExecutor.Fetcher {
            { url in WebFetchToolExecutor.Response(statusCode: status, finalURL: url, contentType: contentType, data: Data(body.utf8)) }
        }
        let htmlTools = WebFetchToolExecutor(fetcher: fakeFetcher(status: 200, contentType: "text/html; charset=utf-8", body: html))
        checker.expectEqual(await htmlTools.availableTools().map(\.name), ["fetch_url"], "fetch_url nástroj")
        do {
            let result = try await htmlTools.execute(ToolCall(id: "1", name: "fetch_url", arguments: "{\"url\":\"localhost:5173\"}"))
            checker.expect(result.text.contains("Stav: 200"), "HTML výsledek se stavem: \(result.text.prefix(120))")
            checker.expect(result.text.contains("Nadpis"), "HTML výsledek obsahuje text stránky")
            checker.expect(result.text.contains("http://localhost:5173/stranka"), "relativní odkaz je resolvovaný vůči stažené adrese")
        } catch {
            checker.expect(false, "fetch HTML selhal: \(error.localizedDescription)")
        }
        let jsonTools = WebFetchToolExecutor(fetcher: fakeFetcher(status: 404, contentType: "application/json", body: "{\"error\":\"nenalezeno\"}"))
        do {
            let result = try await jsonTools.execute(ToolCall(id: "2", name: "fetch_url", arguments: "{\"url\":\"https://api.example.com/x\"}"))
            checker.expect(result.text.contains("Stav: 404"), "JSON zachová chybový stav: \(result.text.prefix(160))")
            checker.expect(result.text.contains("nenalezeno"), "JSON tělo vráceno")
        } catch {
            checker.expect(false, "fetch JSON selhal: \(error.localizedDescription)")
        }
        let binaryTools = WebFetchToolExecutor(fetcher: fakeFetcher(status: 200, contentType: "image/png", body: "PNGDATA"))
        do {
            let result = try await binaryTools.execute(ToolCall(id: "3", name: "fetch_url", arguments: "{\"url\":\"https://example.com/i.png\"}"))
            checker.expect(result.text.contains("binární"), "binární odpověď bez výpisu obsahu: \(result.text)")
        } catch {
            checker.expect(false, "fetch binární selhal: \(error.localizedDescription)")
        }
        let failingTools = WebFetchToolExecutor(fetcher: { _ in throw MCPError.processExited })
        do {
            _ = try await failingTools.execute(ToolCall(id: "4", name: "fetch_url", arguments: "{\"url\":\"http://localhost:9999\"}"))
            checker.expect(false, "selhání fetche mělo vyhodit chybu srozumitelně pro model")
        } catch {
            checker.expect(error.localizedDescription.contains("nepodařilo stáhnout"), "chyba fetche vysvětlena: \(error.localizedDescription)")
        }
        return TestResult(name: "Vestavěné webové nástroje (fetch_url, extrakce, normalizace)", failures: checker.failures)
    }

    static func testMultimodalEncoding() -> TestResult {
        var checker = Checker()
        let message = APIMessage(
            role: .user,
            content: "Co je na obrázku?",
            imageAttachments: [APIImageAttachment(mimeType: "image/png", base64: "QUJD")]
        )
        let encoded = try? JSONEncoder().encode(message)
        let decoded = encoded.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        let parts = decoded?["content"]?.arrayValue
        checker.expectEqual(parts?.count, 2, "dvě části obsahu (text + obrázek)")
        checker.expectEqual(parts?.first?["type"]?.stringValue, "text", "první část je text")
        checker.expectEqual(parts?.first?["text"]?.stringValue, "Co je na obrázku?", "text části")
        checker.expectEqual(parts?.last?["type"]?.stringValue, "image_url", "druhá část je image_url")
        checker.expectEqual(parts?.last?["image_url"]?["url"]?.stringValue, "data:image/png;base64,QUJD", "data URL obrázku")

        // Zpětné dekódování pole -> text + příloha
        let roundTrip = encoded.flatMap { try? JSONDecoder().decode(APIMessage.self, from: $0) }
        checker.expectEqual(roundTrip?.content, "Co je na obrázku?", "zpětně dekódovaný text")
        checker.expectEqual(roundTrip?.imageAttachments.first?.base64, "QUJD", "zpětně dekódovaný obrázek")

        // Starý formát zprávy bez attachments pole musí jít načíst (zpětná kompatibilita)
        let legacy = "{\"id\":\"00000000-0000-0000-0000-000000000001\",\"role\":\"user\",\"content\":\"Ahoj\",\"createdAt\":\"2026-01-01T00:00:00Z\"}"
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let old = try? decoder.decode(StoredMessage.self, from: Data(legacy.utf8))
        checker.expectEqual(old?.content, "Ahoj", "stará zpráva bez příloh se načte")
        checker.expect(old?.attachments == nil, "přílohy staré zprávy jsou nil")
        return TestResult(name: "Multimodální zprávy (obrázky) + zpětná kompatibilita", failures: checker.failures)
    }

    static func testAttachmentStore() -> TestResult {
        var checker = Checker()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("attach-test-\(UUID().uuidString)", isDirectory: true)
        let store = AttachmentStore(baseDirectory: base)
        do {
            let relative = try store.save(data: Data("fake-png".utf8), extension: ".png")
            checker.expect(relative.hasPrefix("attachments/"), "relativní cesta přílohy: \(relative)")
            let attachment = StoredAttachment(originalName: "screen.png", mimeType: "image/png", storedFileName: relative)
            let loaded = store.data(for: attachment)
            checker.expectEqual(loaded.map { String(data: $0, encoding: .utf8) }, "fake-png", "načtená data přílohy")
        } catch {
            checker.expect(false, "Uložení přílohy selhalo: \(error.localizedDescription)")
        }
        return TestResult(name: "AttachmentStore ukládá a načítá obrázky", failures: checker.failures)
    }

    static func testFileTools() async -> TestResult {
        var checker = Checker()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("filetools-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let tools = FileToolExecutor(allowedRoots: [base])
        defer { try? FileManager.default.removeItem(at: base) }
        do {
            let definitions = await tools.availableTools()
            checker.expectEqual(definitions.map(\.name), ["write_file", "read_file", "list_directory"], "vestavěné nástroje")
            let written = try await tools.execute(ToolCall(id: "1", name: "write_file", arguments: "{\"path\":\"zadani.md\",\"content\":\"# Zadání\\nSplň úkol.\"}"))
            checker.expect(written.text.contains("zadani.md"), "potvrzení zápisu: \(written.text)")
            let onDisk = try? String(contentsOf: base.appendingPathComponent("zadani.md"), encoding: .utf8)
            checker.expectEqual(onDisk, "# Zadání\nSplň úkol.", "obsah souboru na disku")
            let read = try await tools.execute(ToolCall(id: "2", name: "read_file", arguments: "{\"path\":\"zadani.md\"}"))
            checker.expectEqual(read.text, "# Zadání\nSplň úkol.", "read_file vrací obsah")
            let listing = try await tools.execute(ToolCall(id: "3", name: "list_directory", arguments: "{}"))
            checker.expect(listing.text.contains("zadani.md"), "list_directory obsahuje soubor")
        } catch {
            checker.expect(false, "FileTools selhaly: \(error.localizedDescription)")
        }
        // Mimo povolenou oblast (systém + únik přes ..) musí nástroj odmítnout
        do {
            _ = try await tools.execute(ToolCall(id: "4", name: "write_file", arguments: "{\"path\":\"/etc/lumichat-test\",\"content\":\"x\"}"))
            checker.expect(false, "zápis do /etc měl být odmítnut")
        } catch {
            checker.expect(true, "")
        }
        do {
            _ = try await tools.execute(ToolCall(id: "5", name: "write_file", arguments: "{\"path\":\"../utek.md\",\"content\":\"x\"}"))
            checker.expect(false, "únik přes .. měl být odmítnut")
        } catch {
            checker.expect(true, "")
        }
        return TestResult(name: "Vestavěné nástroje pro soubory (+ bezpečnost cest)", failures: checker.failures)
    }

    static func testQuestionTool() async -> TestResult {
        var checker = Checker()
        // Odpověď vrací spojené (očištěné) možnosti, ať jde ověřit i zpracování options.
        let tools = QuestionToolExecutor { request in
            request.options.isEmpty ? "modrá" : request.options.joined(separator: ",")
        }
        do {
            let definitions = await tools.availableTools()
            checker.expectEqual(definitions.map(\.name), ["ask_question"], "nástroj na otázky")
            let answered = try await tools.execute(ToolCall(id: "1", name: "ask_question", arguments: "{\"question\":\"Jakou barvu?\",\"options\":[\" modrá \",\"zelená\",\"modrá\",\"\"]}"))
            checker.expect(answered.text.contains("modrá,zelená"), "odpověď + očištěné options bez duplicit: \(answered.text)")
            let plain = try await tools.execute(ToolCall(id: "2", name: "ask_question", arguments: "{\"question\":\"Jakou barvu?\"}"))
            checker.expect(plain.text.contains("modrá"), "odpověď bez options: \(plain.text)")
        } catch {
            checker.expect(false, "ask_question selhal: \(error.localizedDescription)")
        }
        // Chybějící otázka musí skončit chybou nástroje.
        do {
            _ = try await tools.execute(ToolCall(id: "3", name: "ask_question", arguments: "{}"))
            checker.expect(false, "chybějící question měl být odmítnut")
        } catch {
            checker.expect(true, "")
        }
        // Přeskočená otázka (nil odpověď) vrací modelu vysvětlení místo chyby.
        let skipping = QuestionToolExecutor { _ in nil }
        do {
            let skipped = try await skipping.execute(ToolCall(id: "4", name: "ask_question", arguments: "{\"question\":\"Barvu?\"}"))
            checker.expect(skipped.text.contains("neodpověděl"), "přeskočená otázka: \(skipped.text)")
        } catch {
            checker.expect(false, "přeskočená otázka měla projít: \(error.localizedDescription)")
        }
        return TestResult(name: "Nástroj ask_question (otázka modelu uživateli)", failures: checker.failures)
    }

    static func testToolSequenceNormalizer() -> TestResult {
        var checker = Checker()
        func call(_ id: String, _ name: String) -> ToolCall { ToolCall(id: id, name: name, arguments: "{}") }
        // Historie poškozená přerušeným během: výsledky za další zprávou asistenta,
        // volání d/e úplně bez výsledků, navíc osamocený výsledek "x".
        let stored: [StoredMessage] = [
            StoredMessage(role: .user, content: "udělej zadání"),
            StoredMessage(role: .assistant, content: "", toolCalls: [call("a", "read_file"), call("b", "read_file")]),
            StoredMessage(role: .assistant, content: "", toolCalls: [call("c", "list_directory")]),
            StoredMessage(role: .tool, content: "výsledek a", toolCallId: "a"),
            StoredMessage(role: .tool, content: "výsledek c", toolCallId: "c"),
            StoredMessage(role: .tool, content: "sirotek", toolCallId: "x"),
            StoredMessage(role: .assistant, content: "", toolCalls: [call("d", "read_file"), call("e", "read_file")]),
            StoredMessage(role: .user, content: "pokračuj"),
        ]
        let normalized = ToolSequenceNormalizer.normalized(stored)
        let sequence = normalized.map { message -> String in
            switch message.role {
            case .user: return "user"
            case .assistant: return "assistant[\((message.toolCalls ?? []).map(\.id).joined(separator: ","))]"
            case .tool: return "tool(\(message.toolCallId ?? "?"))"
            case .system: return "system"
            }
        }
        checker.expectEqual(sequence, [
            "user",
            "assistant[a,b]", "tool(a)", "tool(b)",
            "assistant[c]", "tool(c)",
            "assistant[d,e]", "tool(d)", "tool(e)",
            "user",
        ], "pořadí po normalizaci: \(sequence)")
        checker.expect(normalized.contains(where: { $0.toolCallId == "b" && $0.content.contains("není k dispozici") }), "chybějící výsledek b je doplněný")
        checker.expect(!normalized.contains(where: { $0.toolCallId == "x" }), "osamocený výsledek x je zahodený")
        return TestResult(name: "Oprava pořadí tool zpráv v historii (HTTP 400)", failures: checker.failures)
    }

    static func testToolImageDisplayNormalizer() -> TestResult {
        var checker = Checker()
        let first = StoredAttachment(originalName: "a.png", mimeType: "image/png", storedFileName: "attachments/a.png")
        let second = StoredAttachment(originalName: "b.png", mimeType: "image/png", storedFileName: "attachments/b.png")
        let third = StoredAttachment(originalName: "c.txt", mimeType: "text/plain", storedFileName: "attachments/c.txt")
        let fourth = StoredAttachment(originalName: "d.png", mimeType: "image/png", storedFileName: "attachments/d.png")
        let messages: [StoredMessage] = [
            StoredMessage(role: .user, content: "Vytvoř banner"),
            StoredMessage(role: .assistant, content: "", toolCalls: [ToolCall(id: "c1", name: "shot", arguments: "{}")]),
            StoredMessage(role: .tool, content: "screenshot", toolCallId: "c1", attachments: [first]),
            StoredMessage(role: .assistant, content: "", toolCalls: [ToolCall(id: "c2", name: "shot", arguments: "{}")]),
            StoredMessage(role: .tool, content: "screenshot", toolCallId: "c2", attachments: [second, third]),
            StoredMessage(role: .assistant, content: "Hotovo, tady je banner."),
            StoredMessage(role: .user, content: "Ještě jednou"),
            StoredMessage(role: .assistant, content: "", toolCalls: [ToolCall(id: "c3", name: "shot", arguments: "{}")]),
            StoredMessage(role: .tool, content: "screenshot", toolCallId: "c3", attachments: [fourth]),
        ]
        let normalized = ToolImageDisplayNormalizer.normalized(messages)
        checker.expectEqual(normalized[5].attachments?.map(\.id), [second.id], "u finální odpovědi je jen poslední obrázkový výsledek (žádný prázdný mezikrok)")
        checker.expectEqual(normalized[2].attachments?.map(\.id), [first.id], "mezikrokový obrázek zůstane v kartě nástroje")
        checker.expectEqual(normalized[4].attachments?.map(\.id), [third.id], "neobrázková příloha zůstane u nástroje")
        checker.expectEqual(normalized[8].attachments?.map(\.id), [fourth.id], "nedokončený běh obrázek u karty nástroje neztratí")
        checker.expect(normalized[7].attachments == nil, "nedokončený běh nepřesune obrázek k volání nástroje")

        let interrupted: [StoredMessage] = [
            StoredMessage(role: .user, content: "Screenshot"),
            StoredMessage(role: .assistant, content: "", toolCalls: [ToolCall(id: "c1", name: "shot", arguments: "{}")]),
            StoredMessage(role: .tool, content: "screenshot", toolCallId: "c1", attachments: [second]),
        ]
        let kept = ToolImageDisplayNormalizer.normalized(interrupted)
        checker.expectEqual(kept[2].attachments?.map(\.id), [second.id], "nedokončený běh nechá obrázek u výsledku nástroje")
        return TestResult(name: "Obrázky z nástrojů se přesunou k finální odpovědi asistenta", failures: checker.failures)
    }

    static func testToolResultSummary() -> TestResult {
        var checker = Checker()
        func summary(_ content: String, _ name: String) -> String {
            StoredMessage(role: .tool, content: content).toolResultSummary(toolName: name)
        }
        checker.expectEqual(summary(String(repeating: "a", count: 519), "list_directory"), "hotovo", "velký výstup jen prosté hotovo")
        checker.expectEqual(summary("obsah souboru", "read_file"), "hotovo", "přečtený soubor jen hotovo")
        checker.expectEqual(summary("Zapsáno /tmp/a.txt (3 bajtů).", "write_file"), "Zapsáno /tmp/a.txt (3 bajtů).", "write_file beze změny")
        checker.expect(summary("Chyba nástroje read_file: soubor neexistuje.\nDalší řádek", "read_file").hasPrefix("Chyba nástroje"), "chyba se ukáže první řádek")
        checker.expectEqual(summary("Odpověď uživatele na otázku „Barvu?“:\nmodrou", "ask_question"), "odpověděl: modrou", "odpověď na otázku")
        checker.expectEqual(summary("Uživatel na otázku neodpověděl (přeskočil ji). Pokračuj.", "ask_question"), "bez odpovědi", "přeskočená otázka")
        // Srozumitelné popisy činností místo technických názvů a JSON argumentů.
        checker.expectEqual(ToolCall(id: "1", name: "list_directory", arguments: "{\"path\":\"Sites/dev/analytics\"}").activityDescription, "Prohlíží projekt", "list_directory obecně, bez cesty")
        checker.expectEqual(ToolCall(id: "2", name: "read_file", arguments: "{\"path\":\"a/b.md\"}").activityDescription, "Čte podklady v projektu", "read_file obecně, bez cesty")
        checker.expectEqual(ToolCall(id: "3", name: "write_file", arguments: "{\"path\":\"ZADANI.md\",\"content\":\"x\"}").activityDescription, "Ukládá soubor ZADANI.md", "write_file lidsky")
        checker.expectEqual(ToolCall(id: "4", name: "ask_question", arguments: "{}").activityDescription, "Ptá se tě na doplňující otázku", "ask_question lidsky")
        checker.expectEqual(ToolCall(id: "5", name: "filesystem__read_text_file", arguments: "{}").activityDescription, "Používá nástroj: read text file", "MCP nástroj lidsky")
        checker.expectEqual(ToolCall(id: "6", name: "fetch_url", arguments: "{\"url\":\"http://localhost:5173/x\"}").activityDescription, "Stahuje stránku localhost:5173", "fetch_url lidsky s hostitelem")
        checker.expectEqual(ToolCall(id: "7", name: "inspect_url", arguments: "{\"url\":\"example.com\"}").activityDescription, "Otevírá stránku example.com v prohlížeči", "inspect_url lidsky")
        checker.expectEqual(summary("URL: http://localhost:5173 | Stav: 200\nTitulek: Ahoj", "fetch_url"), "URL: http://localhost:5173 | Stav: 200", "fetch_url shrnutí = první řádek")
        return TestResult(name: "Stručné shrnutí výsledků nástrojů pro chat", failures: checker.failures)
    }

    static func testSystemPromptComposer() -> TestResult {
        var checker = Checker()
        checker.expectEqual(SystemPromptComposer.compose(base: "", rules: []), "", "prázdné vstupy")
        checker.expectEqual(SystemPromptComposer.compose(base: "  Buď stručný. ", rules: []), "Buď stručný.", "jen základ")
        let rules = [
            AgentRule(text: "Piš stručně a srozumitelně.", isEnabled: true),
            AgentRule(text: "Vypnuté pravidlo.", isEnabled: false),
            AgentRule(text: "   ", isEnabled: true),
            AgentRule(text: "Netechnicky.", isEnabled: true),
        ]
        checker.expectEqual(
            SystemPromptComposer.compose(base: "Jsi pomocník.", rules: rules),
            "Jsi pomocník.\n\nPravidla, která musíš dodržovat:\n- Piš stručně a srozumitelně.\n- Netechnicky.",
            "základ + jen zapnutá neprázdná pravidla"
        )
        checker.expectEqual(
            SystemPromptComposer.compose(base: "", rules: rules),
            "Pravidla, která musíš dodržovat:\n- Piš stručně a srozumitelně.\n- Netechnicky.",
            "jen pravidla"
        )
        return TestResult(name: "Skládání systémového promptu z pravidel pro agenty", failures: checker.failures)
    }

    static func testCompositeExecutor() async -> TestResult {
        var checker = Checker()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("composite-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let composite = CompositeToolExecutor(executors: [MockTools(), FileToolExecutor(allowedRoots: [base])])
        let names = await composite.availableTools().map(\.name)
        checker.expect(names.contains("echo") && names.contains("write_file"), "sjednocený seznam nástrojů: \(names)")
        do {
            let echo = try await composite.execute(ToolCall(id: "1", name: "echo", arguments: "{\"text\":\"hi\"}"))
            checker.expectEqual(echo.text, "echo:hi", "směrování na mock nástroj")
            let written = try await composite.execute(ToolCall(id: "2", name: "write_file", arguments: "{\"path\":\"a.txt\",\"content\":\"obsah\"}"))
            checker.expect(written.text.contains("a.txt"), "směrování na souborový nástroj")
        } catch {
            checker.expect(false, "Composite selhal: \(error.localizedDescription)")
        }
        return TestResult(name: "CompositeToolExecutor směruje volání nástrojů", failures: checker.failures)
    }

    static func testMarkdownExport() -> TestResult {
        var checker = Checker()
        var conversation = Conversation(provider: .openRouter, model: "meta/muse-ember-1.1:free")
        conversation.title = "Zadání pro agenta"
        conversation.messages = [
            StoredMessage(role: .user, content: "Připrav zadání"),
            StoredMessage(role: .assistant, content: "Tady je zadání."),
        ]
        let markdown = conversation.markdownExport
        checker.expect(markdown.contains("# Zadání pro agenta"), "nadpis exportu")
        checker.expect(markdown.contains("## Uživatel"), "sekce uživatele")
        checker.expect(markdown.contains("## Asistent"), "sekce asistenta")
        checker.expect(markdown.contains("Tady je zadání."), "obsah zprávy v exportu")
        return TestResult(name: "Markdown export konverzace", failures: checker.failures)
    }
    static func testTitleGeneration() -> TestResult {
        var checker = Checker()
        checker.expectEqual(TitleGenerator.cleanTitle("\"Nejlepší káva v Praze.\""), "Nejlepší káva v Praze", "uvozovky a tečka pryč")
        checker.expectEqual(TitleGenerator.cleanTitle("  První řádek\nDruhý řádek"), "První řádek", "jen první řádek")
        checker.expectEqual(TitleGenerator.cleanTitle(""), nil, "prázdné -> nil")
        checker.expectEqual(TitleGenerator.cleanTitle("   "), nil, "jen mezery -> nil")
        checker.expectEqual(TitleGenerator.cleanTitle(String(repeating: "a", count: 100))?.count, 60, "max 60 znaků")

        // Legacy JSON konverzace bez titleEdited musí jít načíst
        let legacy = "{\"id\":\"00000000-0000-0000-0000-000000000002\",\"title\":\"Stará\",\"provider\":\"deepSeek\",\"model\":\"deepseek-chat\",\"createdAt\":\"2026-01-01T00:00:00Z\",\"updatedAt\":\"2026-01-01T00:00:00Z\",\"messages\":[]}"
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let old = try? decoder.decode(Conversation.self, from: Data(legacy.utf8))
        checker.expectEqual(old?.title, "Stará", "legacy konverzace se načte")
        checker.expectEqual(old?.titleEdited, false, "legacy titleEdited default false")
        checker.expectEqual(old?.titleGenerated, false, "legacy titleGenerated default false (název se doplní dodatečně)")
        return TestResult(name: "Automatické názvy (čištění + legacy kompatibilita)", failures: checker.failures)
    }
    static func testTextFileDecoder() -> TestResult {
        var checker = Checker()
        let czech = "Příloha č. 1 – faktura za březen"
        let utf8 = Data(czech.utf8)
        checker.expectEqual(TextFileDecoder.decode(utf8), czech, "UTF-8")
        let cp1250 = czech.data(using: .windowsCP1250)!
        let decoded = TextFileDecoder.decode(cp1250)
        checker.expectEqual(decoded, czech, "Windows-1250")
        checker.expect(!(decoded ?? "").contains("稠"), "žádné čínské znaky z chybného UTF-16")
        let utf16 = czech.data(using: .utf16)!
        checker.expectEqual(TextFileDecoder.decode(utf16), czech, "UTF-16 s BOM")
        let utf16le = czech.data(using: .utf16LittleEndian)!
        checker.expectEqual(TextFileDecoder.decode(utf16le), czech, "UTF-16LE bez BOM")
        return TestResult(name: "Dekódování textových souborů (UTF-8/UTF-16/CP1250)", failures: checker.failures)
    }

    static func testXLSXExtraction() -> TestResult {
        var checker = Checker()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lumichat-xlsx-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let xl = dir.appendingPathComponent("xl")
        let relsDir = xl.appendingPathComponent("_rels")
        let sheetsDir = xl.appendingPathComponent("worksheets")
        do {
            try FileManager.default.createDirectory(at: relsDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: sheetsDir, withIntermediateDirectories: true)
            try Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
              <sheets><sheet name="Prodej" sheetId="1" r:id="rId1"/></sheets>
            </workbook>
            """.utf8).write(to: xl.appendingPathComponent("workbook.xml"))
            try Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
            </Relationships>
            """.utf8).write(to: relsDir.appendingPathComponent("workbook.xml.rels"))
            try Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
              <si><t>Produkt</t></si><si><t>Množství</t></si><si><t>Datum</t></si><si><t>Jablka</t></si>
            </sst>
            """.utf8).write(to: xl.appendingPathComponent("sharedStrings.xml"))
            try Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
              <cellXfs count="2"><xf numFmtId="0"/><xf numFmtId="14"/></cellXfs>
            </styleSheet>
            """.utf8).write(to: xl.appendingPathComponent("styles.xml"))
            try Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
              <sheetData>
                <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="C1" t="s"><v>2</v></c></row>
                <row r="2"><c r="A2" t="s"><v>3</v></c><c r="B2"><v>12</v></c><c r="C2" s="1"><v>46031</v></c></row>
                <row r="3"><c r="A3" t="inlineStr"><is><t>Hrušky</t></is></c><c r="B3"><v>5.5</v></c></row>
              </sheetData>
            </worksheet>
            """.utf8).write(to: sheetsDir.appendingPathComponent("sheet1.xml"))

            let zipURL = dir.appendingPathComponent("test.xlsx")
            let zip = Process()
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            zip.arguments = ["-q", "-r", zipURL.path, "."]
            zip.currentDirectoryURL = dir
            try zip.run()
            zip.waitUntilExit()
            checker.expectEqual(zip.terminationStatus, 0, "zip vytvoří testovací xlsx")

            let text = try XLSXExtractor.extractText(from: zipURL)
            checker.expect(text.contains("### List: Prodej"), "název listu")
            checker.expect(text.contains("| Produkt | Množství | Datum |"), "hlavička tabulky")
            checker.expect(text.contains("| Jablka | 12 | 2026-01-09 |"), "sdílené řetězce, číslo a datum")
            checker.expect(text.contains("| Hrušky | 5.5 |"), "inline text a desetinné číslo")
        } catch {
            checker.expect(false, "extrakce xlsx selhala: \(error.localizedDescription)")
        }
        return TestResult(name: "Čtení sešitu Excel (.xlsx)", failures: checker.failures)
    }

    static func testSidebarGrouping() -> TestResult {
        var checker = Checker()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 12))!
        func conv(dayOffset: Int, hour: Int) -> Conversation {
            let date = calendar.date(byAdding: .day, value: dayOffset, to: calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: hour))!)!
            var c = Conversation(provider: .deepSeek, model: "deepseek-chat", createdAt: date, updatedAt: date)
            return c
        }
        let today1 = conv(dayOffset: 0, hour: 9)
        var today2 = conv(dayOffset: 0, hour: 11)
        let yesterday = conv(dayOffset: -1, hour: 10)
        let older = conv(dayOffset: -5, hour: 10)
        // Starší musí být před včerejškem v seznamu níže poskládané podle updatedAt sestupně
        let groups = ConversationGrouping.groups([older, today1, yesterday, today2], now: now, calendar: calendar)
        checker.expectEqual(groups.map(\.title), ["Dnes", "Včera", "Starší"], "pořadí sekcí Dnes/Včera/Starší")
        checker.expectEqual(groups.first?.items.first?.id, today2.id, "dnešní nejnovější první")
        checker.expectEqual(groups.first?.items.count, 2, "dva dnešní chaty")
        checker.expectEqual(groups.last?.items.first?.id, older.id, "starší v poslední sekci")

        // Legacy JSON bez archivedAt
        let legacy = "{\"id\":\"00000000-0000-0000-0000-000000000003\",\"title\":\"Stará\",\"provider\":\"deepSeek\",\"model\":\"deepseek-chat\",\"createdAt\":\"2026-01-01T00:00:00Z\",\"updatedAt\":\"2026-01-01T00:00:00Z\",\"messages\":[]}"
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let old = try? decoder.decode(Conversation.self, from: Data(legacy.utf8))
        checker.expect(old?.archivedAt == nil, "legacy konverzace je aktivní (archivedAt nil)")
        return TestResult(name: "Sidebar grouping Dnes/Včera/Starší + archiv kompatibilita", failures: checker.failures)
    }
}

