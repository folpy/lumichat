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
}

public struct MCPConfigFile: Codable, Equatable, Sendable {
    public var servers: [MCPServerConfig]
    public init(servers: [MCPServerConfig] = []) { self.servers = servers }

    /// Podporuje i formát Claude Desktop: {"mcpServers": {"nazev": {"command": "...", "args": [...]}}}
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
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
    }

    enum CodingKeys: String, CodingKey { case servers, mcpServers }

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

    public static func load(from fileURL: URL = defaultFileURL) -> MCPConfigFile {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return MCPConfigFile() }
        return (try? JSONDecoder().decode(MCPConfigFile.self, from: data)) ?? MCPConfigFile()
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

public actor MCPClient: ToolExecuting {
    public let config: MCPServerConfig
    public private(set) var toolInfos: [MCPToolInfo] = []

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stdoutBuffer = LineBuffer()
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var nextID = 1
    private var started = false
    private let requestTimeout: TimeInterval

    public init(config: MCPServerConfig, requestTimeout: TimeInterval = 120) {
        self.config = config
        self.requestTimeout = requestTimeout
    }

    public var isRunning: Bool { process?.isRunning ?? false }

    /// Spustí proces, provede initialize handshake a načte seznam nástrojů.
    public func start() async throws {
        if started, isRunning { return }
        let process = Process()
        let expandedCommand = (config.command as NSString).expandingTildeInPath
        if expandedCommand.contains("/") {
            process.executableURL = URL(fileURLWithPath: expandedCommand)
            process.arguments = config.args
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [expandedCommand] + config.args
        }
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in config.env { environment[key] = value }
        process.environment = environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = Pipe()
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
    }

    public func stop() {
        process?.terminationHandler = nil
        stdoutHandle?.readabilityHandler = nil
        process?.terminate()
        process = nil
        stdinHandle = nil
        stdoutHandle = nil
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

    public func execute(_ call: ToolCall) async throws -> String {
        if !isRunning { try await start() }
        let arguments = JSONValue(jsonString: call.arguments.isEmpty ? "{}" : call.arguments) ?? .object([:])
        let result = try await request(
            method: "tools/call",
            params: .object([
                "name": .string(call.name),
                "arguments": arguments,
            ])
        )
        var texts: [String] = []
        if let content = result["content"]?.arrayValue {
            for item in content {
                if let text = item["text"]?.stringValue { texts.append(text) }
            }
        }
        let text = texts.joined(separator: "\n")
        if result["isError"] == .bool(true) {
            throw MCPError.toolError(text.isEmpty ? "Nástroj \(call.name) selhal." : text)
        }
        if !text.isEmpty { return text }
        if let structured = result["structuredContent"] {
            return structured.encodedString()
        }
        return result.encodedString()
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
                inputSchema: schema
            )
        }
    }
}

// MARK: - Registr agregující více serverů

public actor MCPToolRegistry: ToolExecuting {
    private var configs: [MCPServerConfig]
    private var clients: [String: MCPClient] = [:]
    private var routing: [String: (server: String, tool: String)] = [:]
    private var started = false
    public private(set) var lastErrors: [String: String] = [:]

    public init(configs: [MCPServerConfig]) {
        self.configs = configs.filter { $0.enabled }
    }

    public func update(configs: [MCPServerConfig]) async {
        await stopAll()
        self.configs = configs.filter { $0.enabled }
        started = false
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
        started = true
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

    public func execute(_ call: ToolCall) async throws -> String {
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
    }
}
