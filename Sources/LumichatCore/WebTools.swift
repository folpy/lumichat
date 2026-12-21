import Foundation

/// Vestavěné nástroje pro kontrolu běžících webových aplikací/stránek (včetně localhost) –
/// model nemusí záviset na externím Chrome MCP, ať může stránku skutečně otevřít a zhodnotit.
/// `fetch_url` stahuje odpověď serveru bez JavaScriptu, `inspect_url` (vrstva aplikace)
/// stránku vykreslí v integrovaném prohlížeči a vrátí i snímek obrazovky.

/// Instrukce o vestavěných webových nástrojích pro systémový prompt – bez nich by model
/// dál tvrdil, že na běžící aplikaci nemá přístup, i když nástroje má k dispozici.
public enum AgentCapabilities {
    public static let systemPrompt = """
    Vestavěné nástroje pro web máš přímo v aplikaci, nezávisle na MCP serverech:
    - fetch_url stáhne URL (běžící webovou aplikaci, API i veřejnou stránku, včetně http://localhost:…) a vrátí její obsah bez JavaScriptu.
    - inspect_url stránku otevře v integrovaném prohlížeči, počká na vykreslení a vrátí snímek obrazovky jako obrázek, viditelný text, odkazy a ovládací prvky i informaci o přetečení stránky přes šířku okna. Šířku a výšku okna volitelně nastav (např. 1280×800 pro notebook, 390×844 pro mobil) – hodí se pro kontrolu responzivního rozložení.
    Když uživatel chce zkontrolovat běžící aplikaci nebo stránku, použij tyto nástroje a vycházej ze skutečně načteného obsahu/snímku – nikdy netvrď, že na běžící aplikaci nemáš přístup nebo že ji odsud nemůžeš otevřít. Když v seznamu nástrojů chybí MCP nástroje prohlížeče (např. chrome_devtools__navigate_page), neznamená to, že stránku otevřít nemůžeš – použij fetch_url/inspect_url. Adresu bez schématu doplň sama (localhost a .local přes http://, ostatní přes https://). Když adresu neznáš, zeptej se uživatele. Pro vizuální a responzivní kontrolu použij inspect_url, pro obsah/API a ověření odpovědi serveru fetch_url.
    Když má uživatel od tebe dostat text k dalšímu předání nebo zkopírování (např. zadání či zprávu pro jiného agenta), zabal celý takový text do markdownového kódového bloku s jazykem `text` (trojité zpětné apostrofy), aby se v aplikaci zobrazil jako kopírovací box s tlačítkem Kopírovat. Kolem něj napiš jen krátký úvod a případně poznámku.
    """
}

/// Odkaz vytažený ze stránky.
public struct WebPageLink: Equatable, Sendable {
    public var text: String
    public var url: String
    public init(text: String, url: String) {
        self.text = text
        self.url = url
    }
}

/// Textový obsah stránky po vytažení z HTML (bez skriptů a stylů).
public struct WebPageContent: Equatable, Sendable {
    public var title: String?
    public var text: String
    public var links: [WebPageLink]

    public init(title: String? = nil, text: String = "", links: [WebPageLink] = []) {
        self.title = title
        self.text = text
        self.links = links
    }
}

/// Čištění HTML na čitelný text: odkaz-normalizace vůči base URL, entity, prázdné řádky pryč.
public enum WebPageExtractor {
    public static func extract(html: String, baseURL: URL?) -> WebPageContent {
        let title = firstMatch(in: html, pattern: "<title[^>]*>(.*?)</title>")
            .map { cleanText(decodeEntities(stripTags($0))) }

        let links = extractLinks(from: html, baseURL: baseURL)

        var body = html
        body = replacing(body, pattern: "<(script|style)[^>]*>.*?</\\1\\s*>")
        body = replacing(body, pattern: "<!--.*?-->")
        // Konce blokových prvků a <br> jako nové řádky.
        body = replacing(body, pattern: "<br\\s*/?>", with: "\n")
        body = replacing(body, pattern: "</(p|div|li|ul|ol|tr|table|section|article|header|footer|main|nav|h[1-6]|blockquote|pre|form|fieldset)\\s*>", with: "\n")
        body = decodeEntities(stripTags(body))
        let text = body
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return WebPageContent(title: (title?.isEmpty == false) ? title : nil, text: text, links: links)
    }

    private static func extractLinks(from html: String, baseURL: URL?) -> [WebPageLink] {
        var links: [WebPageLink] = []
        var seen: Set<String> = []
        let pattern = "<a\\s[^>]*?href\\s*=\\s*\"([^\"]*)\"[^>]*>(.*?)</a>|<a\\s[^>]*?href\\s*=\\s*'([^']*)'[^>]*>(.*?)</a>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let nsRange = NSRange(html.startIndex..., in: html)
        for match in regex.matches(in: html, range: nsRange) {
            guard match.numberOfRanges >= 5,
                  let hrefRange = Range(match.range(at: 1), in: html) ?? Range(match.range(at: 3), in: html),
                  let labelRange = Range(match.range(at: 2), in: html) ?? Range(match.range(at: 4), in: html) else { continue }
            let href = String(html[hrefRange]).trimmingCharacters(in: .whitespaces)
            guard !href.isEmpty, !href.hasPrefix("#"), !href.hasPrefix("javascript:"), !href.hasPrefix("mailto:") else { continue }
            let absolute: URL?
            if let baseURL {
                absolute = URL(string: href, relativeTo: baseURL)?.absoluteURL
            } else {
                absolute = URL(string: href)
            }
            guard let absolute, absolute.scheme == "http" || absolute.scheme == "https" else { continue }
            let urlString = absolute.absoluteString
            guard seen.insert(urlString).inserted else { continue }
            let label = cleanText(decodeEntities(stripTags(String(html[labelRange]))))
            links.append(WebPageLink(text: label, url: urlString))
            if links.count >= 80 { break }
        }
        return links
    }

    static func stripTags(_ html: String) -> String {
        replacing(html, pattern: "<[^>]*>")
    }

    static func cleanText(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    /// Dekódování HTML entit (&amp;, &lt;, numerické &#123; / &#x1F600; …). &amp; až nakonec,
    /// ať se „&amp;lt;“ nerozbalí dvakrát.
    public static func decodeEntities(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "&", let semi = text[index...].firstIndex(of: ";"),
                  text.distance(from: index, to: semi) <= 12 else {
                result.append(text[index])
                index = text.index(after: index)
                continue
            }
            let entity = String(text[text.index(after: index)..<semi])
            let decoded: String?
            switch entity {
            case "lt": decoded = "<"
            case "gt": decoded = ">"
            case "quot": decoded = "\""
            case "apos", "#39": decoded = "'"
            case "nbsp": decoded = " "
            default:
                if entity.hasPrefix("#x") || entity.hasPrefix("#X"),
                   let value = UInt32(entity.dropFirst(2), radix: 16),
                   let scalar = UnicodeScalar(value) {
                    decoded = String(scalar)
                } else if entity.hasPrefix("#"),
                          let value = UInt32(entity.dropFirst()),
                          let scalar = UnicodeScalar(value) {
                    decoded = String(scalar)
                } else {
                    decoded = nil
                }
            }
            if let decoded {
                result += decoded
                index = text.index(after: semi)
            } else if entity == "amp" {
                result.append("&")
                index = text.index(after: semi)
            } else {
                result.append(text[index])
                index = text.index(after: index)
            }
        }
        return result
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return nil }
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func replacing(_ text: String, pattern: String, with replacement: String = " ") -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
    }
}

/// Normalizace adresy od modelu: „localhost:5173/x“ → http, „example.com“ → https,
/// povolené jen http/https, bez přihlašovacích údajů v URL a bez cloudové metadata adresy.
public enum WebURLNormalizer {
    public static func normalize(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MCPError.toolError("Chybí url – zadej adresu stránky (např. http://localhost:5173).")
        }
        var candidate = trimmed
        if !hasScheme(candidate) {
            let hostPart = candidate.split(separator: "/", maxSplits: 1).first.map(String.init) ?? candidate
            let isLocal = hostPart.hasPrefix("localhost") || hostPart.hasPrefix("127.") || hostPart.hasPrefix("[::1]")
                || hostPart.hasSuffix(".local") || hostPart.contains(":")
            candidate = (isLocal ? "http://" : "https://") + candidate
        }
        guard var components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            throw MCPError.toolError("„\(trimmed)“ není platná http(s) adresa.")
        }
        guard components.user == nil, components.password == nil else {
            throw MCPError.toolError("Adresa nesmí obsahovat přihlašovací údaje – přihlášení řeš v prohlížeči, ne v URL.")
        }
        let lowerHost = host.lowercased()
        guard lowerHost != "metadata.google.internal", lowerHost != "metadata", host != "169.254.169.254" else {
            throw MCPError.toolError("Tuhle adresu (cloudová metadata) otevřít nedovolím.")
        }
        components.scheme = scheme
        guard let url = components.url else {
            throw MCPError.toolError("„\(trimmed)“ není platná http(s) adresa.")
        }
        return url
    }

    /// Hostitel pro stručný popis činnosti („Otevírá localhost:5173“).
    public static func hostLabel(_ raw: String) -> String? {
        guard let url = try? normalize(raw), let host = url.host else { return nil }
        if let port = url.port { return "\(host):\(port)" }
        return host
    }

    private static func hasScheme(_ value: String) -> Bool {
        guard let separator = value.range(of: "://") else { return false }
        let scheme = value[..<separator.lowerBound]
        return !scheme.isEmpty && scheme.allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }
    }
}

/// Argumenty nástrojů pro prohlížení stránky – společné pro fetch i inspect.
public struct WebPageRequest: Equatable, Sendable {
    public var url: URL
    public var width: Int
    public var height: Int
    public var waitMilliseconds: Int
    public var includeScreenshot: Bool

    public init(url: URL, width: Int = 1280, height: Int = 900, waitMilliseconds: Int = 800, includeScreenshot: Bool = true) {
        self.url = url
        self.width = width
        self.height = height
        self.waitMilliseconds = waitMilliseconds
        self.includeScreenshot = includeScreenshot
    }

    /// - Parameter toolName: pro chybovou zprávu (fetch_url / inspect_url).
    public static func parse(arguments: String, toolName: String) throws -> WebPageRequest {
        let args = JSONValue(jsonString: arguments) ?? .object([:])
        guard let rawURL = args["url"]?.stringValue else {
            throw MCPError.toolError("\(toolName): chybí url.")
        }
        let url = try WebURLNormalizer.normalize(rawURL)
        func clamped(_ key: String, default value: Int, range: ClosedRange<Int>) -> Int {
            guard let number = args[key]?.numberValue else { return value }
            return min(max(Int(number), range.lowerBound), range.upperBound)
        }
        var includeScreenshot = true
        if case .bool(let flag) = args["screenshot"] ?? .null {
            includeScreenshot = flag
        }
        return WebPageRequest(
            url: url,
            width: clamped("width", default: 1280, range: 320...2560),
            height: clamped("height", default: 900, range: 320...2000),
            waitMilliseconds: clamped("wait_ms", default: 800, range: 0...5000),
            includeScreenshot: includeScreenshot
        )
    }
}

/// Stažení stránky/adresy bez vykreslení (běžící aplikace, API, veřejné stránky).
public actor WebFetchToolExecutor: ToolExecuting {
    public nonisolated static let toolName = "fetch_url"
    public nonisolated static var toolCount: Int { 1 }

    public struct Response: Sendable {
        public var statusCode: Int
        public var finalURL: URL
        public var contentType: String?
        public var data: Data

        public init(statusCode: Int, finalURL: URL, contentType: String?, data: Data) {
            self.statusCode = statusCode
            self.finalURL = finalURL
            self.contentType = contentType
            self.data = data
        }
    }

    public typealias Fetcher = @Sendable (URL) async throws -> Response

    private let fetcher: Fetcher
    private let maxBytes = 2_000_000
    private let maxTextCharacters = 100_000

    public init(fetcher: @escaping Fetcher = { url in try await WebFetchToolExecutor.performDefaultFetch(url) }) {
        self.fetcher = fetcher
    }

    public nonisolated static func performDefaultFetch(_ url: URL) async throws -> Response {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("text/html,application/xhtml+xml,application/json,text/plain;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .default)
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MCPError.toolError("Server nevrátil platnou HTTP odpověď pro \(url.absoluteString).")
        }
        var data = Data()
        data.reserveCapacity(64 * 1024)
        for try await byte in bytes {
            data.append(byte)
            if data.count >= 2_000_000 { break }
        }
        return Response(
            statusCode: http.statusCode,
            finalURL: http.url ?? url,
            contentType: http.value(forHTTPHeaderField: "Content-Type"),
            data: data
        )
    }

    public func availableTools() async -> [ChatToolDefinition] {
        [
            ChatToolDefinition(
                name: Self.toolName,
                description: "Stáhne stránku nebo API adresu (včetně běžící aplikace na http://localhost:…) a vrátí její obsah bez JavaScriptu: pro HTML vytažený text, titulek a odkazy, pro JSON/text odpověď serveru. Hodí se pro kontrolu dat a odpovědí serveru; pro vizuální/responzivní kontrolu stránky použij inspect_url. Uživatel volání předem schvaluje.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "url": .object(["type": .string("string"), "description": .string("Adresa stránky/API, např. http://localhost:5173 nebo https://example.com")]),
                    ]),
                    "required": .array([.string("url")]),
                ])
            ),
        ]
    }

    public func execute(_ call: ToolCall) async throws -> ToolResult {
        let request = try WebPageRequest.parse(arguments: call.arguments, toolName: Self.toolName)
        do {
            let response = try await fetcher(request.url)
            return .textOnly(format(response))
        } catch {
            throw MCPError.toolError(
                "Stránku \(request.url.absoluteString) se nepodařilo stáhnout: \(error.localizedDescription) Zkontroluj, že aplikace běží a adresa/port sedí."
            )
        }
    }

    func format(_ response: Response) -> String {
        var lines = [
            "URL: \(response.finalURL.absoluteString) | Stav: \(response.statusCode)",
        ]
        if let contentType = response.contentType {
            lines.append("Content-Type: \(contentType)")
        }
        let truncatedBytes = response.data.count >= maxBytes
        let contentType = (response.contentType ?? "").lowercased()
        let isHTML = contentType.contains("text/html")
        let isTextLike = isHTML || contentType.contains("json") || contentType.contains("xml")
            || contentType.hasPrefix("text/") || contentType.isEmpty

        guard isTextLike else {
            lines.append("Tělo je binární odpověď (\(response.data.count) bajtů), obsah nezobrazuji.")
            return lines.joined(separator: "\n")
        }

        let rawText = String(data: response.data, encoding: .utf8)
            ?? String(data: response.data, encoding: .utf16)
            ?? String(decoding: response.data, as: UTF8.self)

        if isHTML {
            let page = WebPageExtractor.extract(html: rawText, baseURL: response.finalURL)
            if let title = page.title {
                lines.append("Titulek: \(title)")
            }
            lines.append("")
            lines.append(truncate(page.text))
            if !page.links.isEmpty {
                lines.append("")
                lines.append("Odkazy:")
                lines += page.links.map { "- \($0.text.isEmpty ? $0.url : "\($0.text) -> \($0.url)")" }
            }
        } else {
            lines.append("")
            lines.append(truncate(rawText.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        if truncatedBytes {
            lines.append("")
            lines.append("[… odpověď byla velká, zbytek se nestáhl …]")
        }
        return lines.joined(separator: "\n")
    }

    private func truncate(_ text: String) -> String {
        guard text.count > maxTextCharacters else { return text }
        return String(text.prefix(maxTextCharacters)) + "\n\n[… zkráceno …]"
    }
}
