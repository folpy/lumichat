import Foundation

/// Vestavěné nástroje pro práci se soubory – typicky na přípravu zadání pro (coding) agenty:
/// model napíše soubor (např. ZADANI.md do projektu), uživatel každé volání nejdřív schválí v UI.
/// Bezpečnost: povolené jsou jen kořeny pod [allowedRoots] (domov + /tmp), systémové cesty a interní data aplikace se odmítnou.
public actor FileToolExecutor: ToolExecuting {
    public let allowedRoots: [URL]
    private let maxReadCharacters = 200_000
    private let maxListEntries = 200

    public init(allowedRoots: [URL]? = nil) {
        if let allowedRoots {
            self.allowedRoots = allowedRoots.map { $0.standardizedFileURL }
        } else {
            var roots = [FileManager.default.homeDirectoryForCurrentUser]
            roots.append(URL(fileURLWithPath: "/tmp"))
            self.allowedRoots = roots.map { $0.standardizedFileURL }
        }
    }

    public nonisolated static let writeToolName = "write_file"
    public nonisolated static let readToolName = "read_file"
    public nonisolated static let listToolName = "list_directory"
    public nonisolated static var toolCount: Int { 3 }

    private func schema(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array(required.map { .string($0) }),
        ])
    }

    public func availableTools() async -> [ChatToolDefinition] {
        [
            ChatToolDefinition(
                name: Self.writeToolName,
                description: "Zapíše textový soubor (vytvoří nadřazené složky). Relativní cesta se ukládá do domovského adresáře. Uživatel zápis předem schvaluje v UI, takže soubor klidně připrav i s delším obsahem (např. zadání pro agenta).",
                parameters: schema([
                    "path": .object(["type": .string("string"), "description": .string("Cesta k souboru, např. ~/Documents/projekt/ZADANI.md nebo relativně dokumenty/zadani.md")]),
                    "content": .object(["type": .string("string"), "description": .string("Kompletní obsah souboru")]),
                ], required: ["path", "content"])
            ),
            ChatToolDefinition(
                name: Self.readToolName,
                description: "Přečte textový soubor zeptaný uživatelem schválením. Vrací obsah oříznutý na rozumnou velikost.",
                parameters: schema([
                    "path": .object(["type": .string("string"), "description": .string("Cesta k souboru")]),
                ], required: ["path"])
            ),
            ChatToolDefinition(
                name: Self.listToolName,
                description: "Vypíše obsah adresáře (soubory a podsložky).",
                parameters: schema([
                    "path": .object(["type": .string("string"), "description": .string("Cesta k adresáři, prázdné = domovský adresář")]),
                ], required: [])
            ),
        ]
    }

    public func execute(_ call: ToolCall) async throws -> ToolResult {
        let args = JSONValue(jsonString: call.arguments) ?? .object([:])
        switch call.name {
        case Self.writeToolName:
            guard let path = args["path"]?.stringValue, !path.isEmpty,
                  let content = args["content"]?.stringValue else {
                throw MCPError.toolError("write_file: chybí path nebo content.")
            }
            return .textOnly(try writeFile(path: path, content: content))
        case Self.readToolName:
            guard let path = args["path"]?.stringValue, !path.isEmpty else {
                throw MCPError.toolError("read_file: chybí path.")
            }
            return .textOnly(try readFile(path: path))
        case Self.listToolName:
            let path = args["path"]?.stringValue ?? ""
            return .textOnly(try listDirectory(path: path.isEmpty ? allowedRoots[0].path : path))
        default:
            throw MCPError.toolError("Neznámý vestavěný nástroj \(call.name).")
        }
    }

    // MARK: - Implementace

    func resolve(path: String) throws -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        let url: URL
        if expanded.hasPrefix("/") {
            url = URL(fileURLWithPath: expanded).standardizedFileURL
        } else {
            url = allowedRoots[0].appendingPathComponent(expanded).standardizedFileURL
        }
        guard isAllowed(url) else {
            throw MCPError.toolError("Cesta \(path) je mimo povolené oblasti (domovský adresář a /tmp). Systémové a interní cesty zapisovat nedovolím.")
        }
        return url
    }

    private func isAllowed(_ url: URL) -> Bool {
        let path = url.path
        // Systémové oblasti nikdy.
        for denied in ["/System", "/usr", "/bin", "/sbin", "/etc", "/Library", "/private"] where path == denied || path.hasPrefix(denied + "/") {
            return false
        }
        // Interní data aplikace (konverzace, MCP config) – ani omylem.
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lumichat").standardizedFileURL.path
        if path == support || path.hasPrefix(support + "/") { return false }
        // Citlivé složky v domově.
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        for denied in ["/.ssh"] where path == home + denied || path.hasPrefix(home + denied + "/") {
            return false
        }
        return allowedRoots.contains { root in
            path == root.path || path.hasPrefix(root.path + "/")
        }
    }

    func writeFile(path: String, content: String) throws -> String {
        let url = try resolve(path: path)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            throw MCPError.toolError("write_file: \(path) je adresář, ne soubor.")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(content.utf8)
        try data.write(to: url, options: [.atomic])
        return "Zapsáno \(url.path) (\(data.count) bajtů)."
    }

    func readFile(path: String) throws -> String {
        let url = try resolve(path: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MCPError.toolError("read_file: soubor \(path) neexistuje.")
        }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw MCPError.toolError("read_file: \(path) není textový soubor.")
        }
        if text.count > maxReadCharacters {
            return String(text.prefix(maxReadCharacters)) + "\n\n[… zkráceno …]"
        }
        return text
    }

    func listDirectory(path: String) throws -> String {
        let url = try resolve(path: path)
        let entries = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        let lines = entries
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            .prefix(maxListEntries)
            .map { entry -> String in
                let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                return isDir ? entry.lastPathComponent + "/" : entry.lastPathComponent
            }
        return lines.isEmpty ? "(prázdný adresář)" : lines.joined(separator: "\n")
    }
}

/// Sloučí více executorů (vestavěné nástroje + MCP registry) do jednoho pro ChatEngine.
public actor CompositeToolExecutor: ToolExecuting {
    private let executors: [any ToolExecuting]

    public init(executors: [any ToolExecuting]) {
        self.executors = executors
    }

    public func availableTools() async -> [ChatToolDefinition] {
        var seen: Set<String> = []
        var result: [ChatToolDefinition] = []
        for executor in executors {
            for tool in await executor.availableTools() where !seen.contains(tool.name) {
                seen.insert(tool.name)
                result.append(tool)
            }
        }
        return result
    }

    public func execute(_ call: ToolCall) async throws -> ToolResult {
        for executor in executors {
            let tools = await executor.availableTools()
            if tools.contains(where: { $0.name == call.name }) {
                return try await executor.execute(call)
            }
        }
        throw MCPError.protocolError("Neznámý nástroj \(call.name).")
    }
}
