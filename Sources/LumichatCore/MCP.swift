import Foundation

// MARK: - Konfigurace MCP serverů

public struct MCPServerConfig: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var command: String
    public var args: [String]
    public var env: [String: String]
    public var enabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        command: String,
        args: [String] = [],
        env: [String: String] = [:],
        enabled: Bool = true
    ) {
        self.id = id; self.name = name; self.command = command
        self.args = args; self.env = env; self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey { case id, name, command, args, env, enabled }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        command = try container.decode(String.self, forKey: .command)
        args = try container.decodeIfPresent([String].self, forKey: .args) ?? []
        env = try container.decodeIfPresent([String: String].self, forKey: .env) ?? [:]
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(command, forKey: .command)
        try container.encode(args, forKey: .args)
        try container.encode(env, forKey: .env)
        try container.encode(enabled, forKey: .enabled)
    }

    /// Přednastavený Chrome DevTools MCP (oficiální server od Googlu) – prohlížeč, stránky,
    /// snapshoty, screenshoty, konzole. Spouští se přes npx; v Nastavení jdou argumenty upravit
    /// (např. `--autoConnect` pro připojení k už běžícímu Chrome, `--headless`, `--browser-url=…`).
    public static var chromeDevTools: MCPServerConfig {
        MCPServerConfig(
            name: "chrome-devtools",
            command: "npx",
            args: ["-y", "chrome-devtools-mcp@latest"],
            enabled: true
        )
    }

    /// Pozná přednastavený (nebo ručně přidaný) Chrome DevTools MCP server.
    public var isChromeDevTools: Bool {
        name == "chrome-devtools" || args.contains { $0.contains("chrome-devtools-mcp") }
    }
}

public struct MCPConfigFile: Codable, Equatable, Sendable {
    public var servers: [MCPServerConfig]
    /// Uživatel Chrome DevTools MCP v Nastavení výslovně odebral – pak se automaticky
    /// nedosazuje zpět, i když ho systém detekuje. (Vypnutí přepínačem sem nepatří.)
    public var chromeDevToolsRemoved: Bool
    public init(servers: [MCPServerConfig] = [], chromeDevToolsRemoved: Bool = false) {
        self.servers = servers
        self.chromeDevToolsRemoved = chromeDevToolsRemoved
    }

    /// Podporuje i formát Claude Desktop: {"mcpServers": {"nazev": {"command": "...", "args": [...]}}}
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        chromeDevToolsRemoved = try container.decodeIfPresent(Bool.self, forKey: .chromeDevToolsRemoved) ?? false
        if let servers = try container.decodeIfPresent([MCPServerConfig].self, forKey: .servers) {
            self.servers = servers
            return
        }
        if let claudeServers = try container.decodeIfPresent([String: ClaudeServer].self, forKey: .mcpServers) {
            servers = claudeServers.map { name, server in
                MCPServerConfig(
                    name: name,
                    command: server.command,
                    args: server.args ?? [],
                    env: server.env ?? [:],
                    enabled: server.enabled ?? true
                )
            }.sorted { $0.name < $1.name }
            return
        }
        servers = []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(servers, forKey: .servers)
        if chromeDevToolsRemoved {
            try container.encode(true, forKey: .chromeDevToolsRemoved)
        }
    }

    enum CodingKeys: String, CodingKey { case servers, mcpServers, chromeDevToolsRemoved }

    /// Jedinečné jméno pro nový server – duplicitní jména shazovala párování serverů
    /// v registru (klient i nástroje se podle jména přepisovaly).
    public static func uniqueServerName(base: String, existingNames: [String]) -> String {
        let taken = Set(existingNames)
        var candidate = base
        var suffix = 2
        while taken.contains(candidate) {
            candidate = "\(base)-\(suffix)"
            suffix += 1
        }
        return candidate
    }

    /// Zajistí jedinečná ID a jména serverů (ručně editovaný/duplicitní config nesmí
    /// rozbít párování v registru ani identity karet v Nastavení).
    public mutating func normalize() {
        var seenIDs: Set<UUID> = []
        var usedNames: [String] = []
        for index in servers.indices {
            if seenIDs.contains(servers[index].id) {
                servers[index].id = UUID()
            }
            seenIDs.insert(servers[index].id)
            let trimmed = servers[index].name.trimmingCharacters(in: .whitespacesAndNewlines)
            let unique = Self.uniqueServerName(
                base: trimmed.isEmpty ? "server" : trimmed,
                existingNames: usedNames
            )
            servers[index].name = unique
            usedNames.append(unique)
        }
    }

    /// Známé umístění aplikace Google Chrome – podle nich se Chrome DevTools MCP
    /// nabízí automaticky, když ho systém detekuje.
    public static var chromeApplicationURLs: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            URL(fileURLWithPath: "/Applications/Google Chrome.app"),
            home.appendingPathComponent("Applications/Google Chrome.app"),
        ]
    }

    public static func isChromeInstalled(at candidateURLs: [URL] = chromeApplicationURLs) -> Bool {
        candidateURLs.contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Chrome DevTools MCP je automaticky dostupný, když je nainstalovaný Chrome
    /// a je dostupné `npx` (přes něj se server spouští; grafická aplikace ho hledá
    /// i v Homebrew/nvm cestách, ne jen v launchd PATH).
    public static func isChromeDevToolsAvailable() -> Bool {
        guard isChromeInstalled() else { return false }
        let directories = MCPClient.pathDirectories(fromPath: ProcessInfo.processInfo.environment["PATH"])
        return MCPClient.resolvedCommandURL("npx", searchDirectories: directories) != nil
    }

    private struct ClaudeServer: Decodable {
        let command: String
        let args: [String]?
        let env: [String: String]?
        let enabled: Bool?
    }

    public static var defaultFileURL: URL {
        LegacyFolderMigration.migrateIfNeeded()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Lumichat/mcp.json")
    }

    /// Efektivní konfigurace: uložené servery + automaticky dosazený Chrome DevTools MCP,
    /// když ho systém detekuje (nainstalovaný Chrome + npx) a uživatel ho výslovně
    /// neodebral. Nemusí se tak přidávat ručně ani po uložení vlastního serveru.
    /// `chromeDevToolsAvailable` je jen pro testy – nil = skutečná detekce systému.
    public static func load(from fileURL: URL = defaultFileURL, chromeDevToolsAvailable: Bool? = nil) -> MCPConfigFile {
        let available = chromeDevToolsAvailable ?? isChromeDevToolsAvailable()
        var config: MCPConfigFile
        if let data = try? Data(contentsOf: fileURL), !data.isEmpty,
           let decoded = try? JSONDecoder().decode(MCPConfigFile.self, from: data) {
            config = decoded
        } else {
            config = MCPConfigFile()
        }
        config.normalize()
        if available, !config.chromeDevToolsRemoved,
           !config.servers.contains(where: \.isChromeDevTools) {
            config.servers.append(.chromeDevTools)
        }
        return config
    }

    public func save(to fileURL: URL = defaultFileURL) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: fileURL, options: [.atomic])
    }
}

// MARK: - Chyby MCP

public enum MCPError: Error, LocalizedError {
    case launchFailed(String)
    case processExited
    case protocolError(String)
    case toolError(String)
    case requestTimeout(String)

    public var errorDescription: String? {
        switch self {
        case .launchFailed(let message): return "Nepodařilo se spustit MCP server: \(message)"
        case .processExited: return "MCP server se ukončil."
        case .protocolError(let message): return "Chyba protokolu MCP: \(message)"
        case .toolError(let message): return message
        case .requestTimeout(let method): return "MCP požadavek \(method) vypršel."
        }
    }
}

public struct MCPToolInfo: Equatable, Sendable {
    public var name: String
    public var description: String?
    public var inputSchema: JSONValue
    public init(name: String, description: String? = nil, inputSchema: JSONValue) {
        self.name = name; self.description = description; self.inputSchema = inputSchema
    }
}

// MARK: - Klient jednoho stdio MCP serveru (JSON-RPC 2.0, NDJSON)

/// Buffer pro stdout procesuse – readabilityHandler může volat z libovolného vlákna.
private final class LineBuffer: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()

    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
    }

    func takeCompleteLines() -> [Data] {
        lock.lock(); defer { lock.unlock() }
        var lines: [Data] = []
        while let newline = data.firstIndex(of: 0x0A) {
            lines.append(data.subdata(in: data.startIndex..<newline))
            data.removeSubrange(data.startIndex...newline)
        }
        return lines
    }
}

/// Sběrač stderr MCP serveru. Bez vypouštění by přeplněná roura server zasekla
/// (npx/Chrome píšou na stderr hodně) a tail posledních řádků pomůže
/// u „Testovat připojení“ ukázat příčinu selhání místo obecné hlášky.
private final class StderrTail: @unchecked Sendable {
    private var text = ""
    private let lock = NSLock()
    private let maxCharacters = 4000

    func append(_ chunk: Data) {
        let piece = String(decoding: chunk, as: UTF8.self)
        lock.lock(); defer { lock.unlock() }
        text += piece
        if text.count > maxCharacters { text = String(text.suffix(maxCharacters)) }
    }

    var tail: String {
        lock.lock(); defer { lock.unlock() }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        text = ""
    }
}

public actor MCPClient: ToolExecuting {
    public let config: MCPServerConfig
    public private(set) var toolInfos: [MCPToolInfo] = []

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var stdoutBuffer = LineBuffer()
    private let stderrBuffer = StderrTail()
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var nextID = 1
    private var started = false
    private let requestTimeout: TimeInterval

    /// Adresáře, kde grafická aplikace spuštěná z Finderu `npx`/`node` nenajde –
    /// její PATH od launchd je jen `/usr/bin:/bin:/usr/sbin:/sbin`, Homebrew chybí.
    public static func extraExecutableDirectories() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var directories = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", home + "/.local/bin"]
        // Node přes nvm: verze sídlí v ~/.nvm/versions/node/<verze>/bin.
        let nvmNodeDirectory = home + "/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmNodeDirectory) {
            for version in versions.sorted() {
                directories.append(nvmNodeDirectory + "/" + version + "/bin")
            }
        }
        return directories
    }

    /// PATH pro MCP proces: známé adresáře navíc + původní PATH aplikace, bez duplicit.
    public static func pathDirectories(fromPath path: String?) -> [String] {
        var directories = extraExecutableDirectories()
        for entry in (path ?? "").split(separator: ":", omittingEmptySubsequences: true) {
            let directory = String(entry)
            if !directories.contains(directory) { directories.append(directory) }
        }
        return directories
    }

    /// Najde spustitelný soubor pro holé jméno příkazu (npx, node, python3…) v PATH adresářích.
    public static func resolvedCommandURL(_ command: String, searchDirectories: [String]) -> URL? {
        for directory in searchDirectories {
            let candidate = (directory as NSString).appendingPathComponent(command)
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    public init(config: MCPServerConfig, requestTimeout: TimeInterval = 120) {
        self.config = config
        self.requestTimeout = requestTimeout
    }

    public var isRunning: Bool { process?.isRunning ?? false }

    /// Spustí proces, provede initialize handshake a načte seznam nástrojů.
    public func start() async throws {
        // Zápis do roury serveru, který právě umřel, jinak aplikaci zabije SIGPIPE
        // místo chyby zachycené jako výjimka z FileHandle.write.
        signal(SIGPIPE, SIG_IGN)
        if started, isRunning { return }
        let process = Process()
        let expandedCommand = (config.command as NSString).expandingTildeInPath
        // Grafická aplikace má PATH jen ze systémových adresářů – holé `npx` by přes /usr/bin/env
        // nenašla. Příkaz proto hledáme i v Homebrew a spol. a do prostředí serveru PATH doplníme.
        let searchDirectories = Self.pathDirectories(fromPath: ProcessInfo.processInfo.environment["PATH"])
        if expandedCommand.contains("/") {
            process.executableURL = URL(fileURLWithPath: expandedCommand)
            process.arguments = config.args
        } else if let resolved = Self.resolvedCommandURL(expandedCommand, searchDirectories: searchDirectories) {
            process.executableURL = resolved
            process.arguments = config.args
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [expandedCommand] + config.args
        }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = searchDirectories.joined(separator: ":")
        for (key, value) in config.env { environment[key] = value }
        process.environment = environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.terminationHandler = { [weak self] _ in
            Task { await self?.handleProcessExit() }
        }

        do {
            try process.run()
        } catch {
            throw MCPError.launchFailed(error.localizedDescription)
        }
        self.process = process
        stdinHandle = stdinPipe.fileHandleForWriting
        stdoutHandle = stdoutPipe.fileHandleForReading
        stderrHandle = stderrPipe.fileHandleForReading
        started = true

        let buffer = stdoutBuffer
        let handle = stdoutPipe.fileHandleForReading
        handle.readabilityHandler = { fileHandle in
            let chunk = fileHandle.availableData
            if chunk.isEmpty {
                fileHandle.readabilityHandler = nil
                Task { await self.handleProcessExit() }
                return
            }
            buffer.append(chunk)
            let lines = buffer.takeCompleteLines()
            if !lines.isEmpty {
                Task { await self.handleLines(lines) }
            }
        }

        let stderrBuffer = self.stderrBuffer
        stderrBuffer.clear()
        let errHandle = stderrPipe.fileHandleForReading
        errHandle.readabilityHandler = { fileHandle in
            let chunk = fileHandle.availableData
            if chunk.isEmpty {
                fileHandle.readabilityHandler = nil
                return
            }
            stderrBuffer.append(chunk)
        }

        do {
            _ = try await request(
                method: "initialize",
                params: .object([
                    "protocolVersion": .string("2025-03-26"),
                    "capabilities": .object([:]),
                    "clientInfo": .object([
                        "name": .string("Lumichat"),
                        "version": .string("0.2.0"),
                    ]),
                ])
            )
            await notify(method: "notifications/initialized", params: .object([:]))

            let listed = try await request(method: "tools/list", params: .object([:]))
            toolInfos = Self.parseTools(listed)
        } catch {
            // Příčina bývá na stderr serveru (chybějící npx, špatný balíček…) – přilep ji k chybě,
            // ať ji uživatel vidí v Nastavení u „Testovat připojení“.
            let tail = stderrBuffer.tail
            if !tail.isEmpty {
                throw MCPError.launchFailed("\(error.localizedDescription)\n\(tail)")
            }
            throw error
        }
    }

    public func stop() {
        process?.terminationHandler = nil
        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        process?.terminate()
        process = nil
        stdinHandle = nil
        stdoutHandle = nil
        stderrHandle = nil
        started = false
        failAllPending(with: MCPError.processExited)
    }

    // MARK: ToolExecuting

    public func availableTools() async -> [ChatToolDefinition] {
        if toolInfos.isEmpty {
            try? await start()
        }
        return toolInfos.map {
            ChatToolDefinition(name: $0.name, description: $0.description, parameters: $0.inputSchema)
        }
    }

    public func execute(_ call: ToolCall) async throws -> ToolResult {
        if !isRunning { try await start() }
        let arguments = JSONValue(jsonString: call.arguments.isEmpty ? "{}" : call.arguments) ?? .object([:])
        let result = try await request(
            method: "tools/call",
            params: .object([
                "name": .string(call.name),
                "arguments": arguments,
            ])
        )
        return try Self.parseCallResult(result, toolName: call.name)
    }

    /// Rozloží výsledek tools/call na text a obrázky. Obrázkové bloky (např. screenshot
    /// z Chrome MCP: {type: "image", data: base64, mimeType: "image/jpeg"}) se vracejí
    /// jako obrázky, aby je model dostal multimodálně – ne jako tuny base64 v textu.
    static func parseCallResult(_ result: JSONValue, toolName: String) throws -> ToolResult {
        var texts: [String] = []
        var images: [APIImageAttachment] = []
        if let content = result["content"]?.arrayValue {
            for item in content {
                switch item["type"]?.stringValue {
                case "text":
                    if let text = item["text"]?.stringValue { texts.append(text) }
                case "image":
                    if let data = item["data"]?.stringValue, !data.isEmpty {
                        images.append(APIImageAttachment(
                            mimeType: item["mimeType"]?.stringValue ?? "image/png",
                            base64: data
                        ))
                    }
                case "resource":
                    if let text = item["resource"]?["text"]?.stringValue {
                        texts.append(text)
                    } else if let blob = item["resource"]?["blob"]?.stringValue, !blob.isEmpty {
                        images.append(APIImageAttachment(
                            mimeType: item["resource"]?["mimeType"]?.stringValue ?? "image/png",
                            base64: blob
                        ))
                    }
                default:
                    break
                }
            }
        }

        var text = texts.joined(separator: "\n")
        if result["isError"] == .bool(true) {
            throw MCPError.toolError(text.isEmpty ? "Nástroj \(toolName) selhal." : text)
        }
        if text.isEmpty {
            if let structured = result["structuredContent"] {
                text = structured.encodedString()
            } else if !images.isEmpty {
                text = "Obrázek z nástroje \(toolName) (screenshot je přiložený jako obrázek)."
            } else {
                text = result.encodedString()
            }
        }
        // Velké výstupy (snapshot stránky, výpis z evaluate_script…) držíme v rozumné velikosti.
        let limit = 200_000
        if text.count > limit {
            text = String(text.prefix(limit)) + "\n\n[… výsledek nástroje zkrácen …]"
        }
        return ToolResult(text: text, images: images)
    }

    // MARK: JSON-RPC

    private func notify(method: String, params: JSONValue) async {
        let message: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "method": .string(method),
            "params": params,
        ])
        writeLine(message)
    }

    private func request(method: String, params: JSONValue) async throws -> JSONValue {
        guard isRunning, let stdinHandle else { throw MCPError.processExited }
        let id = nextID
        nextID += 1
        let message: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": .number(Double(id)),
            "method": .string(method),
            "params": params,
        ])
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
            pending[id] = continuation
            do {
                try writeLine(message, to: stdinHandle)
            } catch {
                pending.removeValue(forKey: id)
                continuation.resume(throwing: error)
                return
            }
            if requestTimeout > 0 {
                let timeout = requestTimeout
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    await self.timeoutRequest(id: id, method: method)
                }
            }
        }
    }

    private func timeoutRequest(id: Int, method: String) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(throwing: MCPError.requestTimeout(method))
    }

    private func writeLine(_ message: JSONValue) {
        guard let stdinHandle else { return }
        try? writeLine(message, to: stdinHandle)
    }

    private func writeLine(_ message: JSONValue, to handle: FileHandle) throws {
        var data = Data(message.encodedString().utf8)
        data.append(0x0A)
        try handle.write(contentsOf: data)
    }

    private func handleLines(_ lines: [Data]) {
        for line in lines where !line.isEmpty {
            guard let message = try? JSONDecoder().decode(JSONValue.self, from: line),
                  let idValue = message["id"],
                  case .number(let rawID) = idValue else { continue }
            let id = Int(rawID)
            guard let continuation = pending.removeValue(forKey: id) else { continue }
            if let errorMessage = message["error"]?["message"]?.stringValue {
                continuation.resume(throwing: MCPError.protocolError(errorMessage))
            } else if let result = message["result"] {
                continuation.resume(returning: result)
            } else {
                continuation.resume(throwing: MCPError.protocolError("Odpověď bez result/error."))
            }
        }
    }

    private func handleProcessExit() {
        started = false
        failAllPending(with: MCPError.processExited)
    }

    private func failAllPending(with error: Error) {
        let continuations = pending
        pending.removeAll()
        for (_, continuation) in continuations {
            continuation.resume(throwing: error)
        }
    }

    static func parseTools(_ result: JSONValue) -> [MCPToolInfo] {
        guard let tools = result["tools"]?.arrayValue else { return [] }
        return tools.compactMap { tool in
            guard let name = tool["name"]?.stringValue else { return nil }
            let schema = tool["inputSchema"] ?? .object([
                "type": .string("object"),
                "properties": .object([:]),
            ])
            return MCPToolInfo(
                name: name,
                description: tool["description"]?.stringValue,
                inputSchema: sanitizedSchema(schema)
            )
        }
    }

    /// Odstraní `$schema` ze schémat nástrojů – část poskytovatelů (OpenAI-kompatibilní API)
    /// ho ve function parameters odmítá, Chrome DevTools MCP ho do každého schématu vkládá.
    static func sanitizedSchema(_ schema: JSONValue) -> JSONValue {
        switch schema {
        case .object(let dict):
            var result: [String: JSONValue] = [:]
            for (key, value) in dict where key != "$schema" {
                result[key] = sanitizedSchema(value)
            }
            return .object(result)
        case .array(let items):
            return .array(items.map(sanitizedSchema))
        default:
            return schema
        }
    }
}

// MARK: - Registr agregující více serverů

public actor MCPToolRegistry: ToolExecuting {
    private var configs: [MCPServerConfig]
    private var clients: [String: MCPClient] = [:]
    private var routing: [String: (server: String, tool: String)] = [:]
    private var started = false
    // Probíhající start: souběžné volání startAll/availableTools na něj musí počkat –
    // jinak (kvůli reentrancy aktoru) vrátí prázdné nástroje a model pak pro celý běh
    // žádné MCP nástroje nedostane (např. prohlížeč), i když server vzápětí naběhne.
    private var isStarting = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    public private(set) var lastErrors: [String: String] = [:]

    public init(configs: [MCPServerConfig]) {
        self.configs = Self.enabledNormalized(configs)
    }

    public func update(configs: [MCPServerConfig]) async {
        await stopAll()
        self.configs = Self.enabledNormalized(configs)
        started = false
    }

    /// Registr páruje klienty podle jména serveru – duplicitní jména by se přepsala
    /// a předchozí server by běžel dál sirotkem. Normalizace zde je poslední pojistka
    /// pro konfigurace mimo load() (ruční volání registru).
    private static func enabledNormalized(_ servers: [MCPServerConfig]) -> [MCPServerConfig] {
        var file = MCPConfigFile(servers: servers)
        file.normalize()
        return file.servers.filter { $0.enabled }
    }

    /// Jméno nástroje exponované modelu: "<server>__<tool>".
    public nonisolated static func exposedName(server: String, tool: String) -> String {
        let sanitized = server.unicodeScalars.map { character in
            CharacterSet.alphanumerics.contains(character) ? String(character) : "_"
        }.joined()
        return "\(sanitized)__\(tool)"
    }

    @discardableResult
    public func startAll() async -> [(server: String, tools: [MCPToolInfo], error: String?)] {
        if started { return await status() }
        if isStarting {
            // Jiné volání právě startuje – počkej na jeho dokončení a vrať skutečný stav,
            // ne prázdný seznam uprostřed startu.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                startWaiters.append(continuation)
            }
            return await status()
        }
        isStarting = true
        defer {
            isStarting = false
            let waiters = startWaiters
            startWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
        var results: [(server: String, tools: [MCPToolInfo], error: String?)] = []
        for config in configs {
            let client = MCPClient(config: config)
            clients[config.name] = client
            do {
                try await client.start()
                let tools = await client.toolInfos
                for tool in tools {
                    routing[Self.exposedName(server: config.name, tool: tool.name)] = (config.name, tool.name)
                }
                results.append((config.name, tools, nil))
            } catch {
                lastErrors[config.name] = error.localizedDescription
                results.append((config.name, [], error.localizedDescription))
            }
        }
        // Označeno jako spuštěné jen když aspoň jeden server opravdu naběhl – když všechny
        // selhaly (např. první npx stažení balíčku nestihlo timeout), další volání start zopakuje,
        // místo aby navždy vracelo prázdné nástroje do restartu aplikace.
        started = results.contains { $0.error == nil }
        return results
    }

    public func status() async -> [(server: String, tools: [MCPToolInfo], error: String?)] {
        var results: [(server: String, tools: [MCPToolInfo], error: String?)] = []
        for config in configs {
            if let client = clients[config.name] {
                results.append((config.name, await client.toolInfos, lastErrors[config.name]))
            } else {
                results.append((config.name, [], nil))
            }
        }
        return results
    }

    public func availableTools() async -> [ChatToolDefinition] {
        if !started { _ = await startAll() }
        var definitions: [ChatToolDefinition] = []
        for config in configs {
            guard let client = clients[config.name] else { continue }
            for info in await client.toolInfos {
                definitions.append(ChatToolDefinition(
                    name: Self.exposedName(server: config.name, tool: info.name),
                    description: info.description,
                    parameters: info.inputSchema
                ))
            }
        }
        return definitions
    }

    public func execute(_ call: ToolCall) async throws -> ToolResult {
        guard let route = routing[call.name] ?? parseExposedName(call.name),
              let client = clients[route.server] else {
            throw MCPError.protocolError("Neznámý nástroj \(call.name).")
        }
        return try await client.execute(ToolCall(id: call.id, name: route.tool, arguments: call.arguments))
    }

    private func parseExposedName(_ name: String) -> (server: String, tool: String)? {
        guard let separator = name.range(of: "__") else { return nil }
        let server = String(name[..<separator.lowerBound])
        let tool = String(name[separator.upperBound...])
        guard clients[server] != nil || configs.contains(where: { $0.name == server }) else { return nil }
        return (server, tool)
    }

    public func stopAll() async {
        for client in clients.values { await client.stop() }
        clients.removeAll()
        routing.removeAll()
        started = false
        isStarting = false
        let waiters = startWaiters
        startWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}
