import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Převede sešit Excel (.xlsx / .xlsm) na textovou tabulku pro model.
/// Formát .xlsx je ZIP s XML soubory, čteme je přímo přes systémový `unzip -p`:
/// sdílené řetězce, názvy listů, hodnoty buněk (čísla, text, formule, data) a styly kvůli datumům.
public enum XLSXExtractor {
    public enum ExtractError: LocalizedError {
        case notXLSX
        case empty

        public var errorDescription: String? {
            switch self {
            case .notXLSX:
                return "Soubor se nepodařilo přečíst jako sešit Excel (.xlsx) – může být poškozený nebo chráněný heslem."
            case .empty:
                return "Sešit Excel je prázdný."
            }
        }
    }

    public static func extractText(from url: URL) throws -> String {
        guard let workbookData = unzipEntry(url, "xl/workbook.xml") else {
            throw ExtractError.notXLSX
        }
        let sharedStrings: [String] = {
            guard let data = unzipEntry(url, "xl/sharedStrings.xml") else { return [] }
            return SharedStringsParser.parse(data)
        }()
        let styles: StylesParser.Styles = {
            guard let data = unzipEntry(url, "xl/styles.xml") else { return .empty }
            return StylesParser.parse(data)
        }()
        let rels: [String: String] = {
            guard let data = unzipEntry(url, "xl/_rels/workbook.xml.rels") else { return [:] }
            return RelsParser.parse(data)
        }()
        var sheets = WorkbookParser.parse(workbookData)
        if sheets.isEmpty {
            // Nouzová varianta, když v workbook.xml nejsou čitelné odkazy na listy.
            for index in 1...50 {
                let name = "xl/worksheets/sheet\(index).xml"
                if unzipEntry(url, name) != nil {
                    sheets.append(.init(name: "List \(index)", relationId: "", fallbackPath: name))
                }
            }
        }
        guard !sheets.isEmpty else { throw ExtractError.notXLSX }

        var sections: [String] = []
        for sheet in sheets {
            let path: String
            if let fallback = sheet.fallbackPath {
                path = fallback
            } else if let target = rels[sheet.relationId] {
                path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
            } else {
                continue
            }
            guard let sheetData = unzipEntry(url, path) else { continue }
            let rows = SheetParser.parse(sheetData, sharedStrings: sharedStrings, styles: styles)
            let table = markdownTable(rows)
            guard !table.isEmpty else { continue }
            sections.append("### List: \(sheet.name)\n\n\(table)")
        }
        guard !sections.isEmpty else { throw ExtractError.empty }
        return sections.joined(separator: "\n\n")
    }

    // MARK: - ZIP

    private static func unzipEntry(_ url: URL, _ entry: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", url.path, entry]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !data.isEmpty else { return nil }
        return data
    }

    // MARK: - Markdown tabulka

    private static let maxRows = 5000
    private static let maxColumns = 200

    static func markdownTable(_ rows: [[String]]) -> String {
        let trimmedRows = rows.drop(while: { $0.allSatisfy { $0.isEmpty } })
        guard !trimmedRows.isEmpty else { return "" }
        var limited = Array(trimmedRows.prefix(maxRows)).map { row -> [String] in
            var r = Array(row.prefix(maxColumns))
            while let last = r.last, last.isEmpty { r.removeLast() }
            return r
        }
        while let last = limited.last, last.isEmpty { limited.removeLast() }
        let columnCount = limited.map(\.count).max() ?? 0
        guard columnCount > 0 else { return "" }

        func padding(_ row: [String]) -> [String] {
            row + Array(repeating: "", count: max(0, columnCount - row.count))
        }
        func cell(_ text: String) -> String {
            text
                .replacingOccurrences(of: "|", with: "\\|")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
        }

        var lines: [String] = []
        let header = padding(limited[0]).map(cell)
        lines.append("| " + header.joined(separator: " | ") + " |")
        lines.append("| " + Array(repeating: "---", count: columnCount).joined(separator: " | ") + " |")
        for row in limited.dropFirst() {
            lines.append("| " + padding(row).map(cell).joined(separator: " | ") + " |")
        }
        if rows.count > maxRows {
            lines.append("\n[… list zkrácen na \(maxRows) řádků …]")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - XML parsery

private final class SharedStringsParser: NSObject, XMLParserDelegate {
    private var strings: [String] = []
    private var current = ""
    private var inSI = false
    private var inPhonetic = false
    private var captureText = false

    static func parse(_ data: Data) -> [String] {
        let parser = SharedStringsParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        return parser.strings
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "si":
            inSI = true
            current = ""
        case "rPh":
            inPhonetic = true
        case "t":
            if inSI && !inPhonetic { captureText = true }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if captureText { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "t":
            captureText = false
        case "rPh":
            inPhonetic = false
        case "si":
            strings.append(current)
            current = ""
            inSI = false
        default:
            break
        }
    }
}

private final class WorkbookParser: NSObject, XMLParserDelegate {
    struct Sheet {
        let name: String
        let relationId: String
        var fallbackPath: String? = nil
    }

    private var sheets: [Sheet] = []

    static func parse(_ data: Data) -> [Sheet] {
        let parser = WorkbookParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        return parser.sheets
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        guard elementName == "sheet" else { return }
        let name = attributeDict["name"] ?? "List"
        let rid = attributeDict["r:id"] ?? attributeDict["id"] ?? ""
        sheets.append(Sheet(name: name, relationId: rid))
    }
}

private final class RelsParser: NSObject, XMLParserDelegate {
    private var map: [String: String] = [:]

    static func parse(_ data: Data) -> [String: String] {
        let parser = RelsParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        return parser.map
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        guard elementName == "Relationship",
              let id = attributeDict["Id"],
              let target = attributeDict["Target"] else { return }
        let type = attributeDict["Type"] ?? ""
        if type.isEmpty || type.contains("worksheet") {
            map[id] = target
        }
    }
}

private final class StylesParser: NSObject, XMLParserDelegate {
    struct Styles {
        var customFormats: [Int: String] = [:]
        var cellFormats: [Int] = []
        static let empty = Styles()
    }

    private var styles = Styles()
    private var currentFormatId: Int?
    private var inCellXfs = false

    static func parse(_ data: Data) -> Styles {
        let parser = StylesParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        return parser.styles
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "numFmt":
            if let id = attributeDict["numFmtId"].flatMap(Int.init),
               let code = attributeDict["formatCode"] {
                styles.customFormats[id] = code
            }
        case "cellXfs":
            inCellXfs = true
        case "xf":
            if inCellXfs {
                styles.cellFormats.append(Int(attributeDict["numFmtId"] ?? "") ?? 0)
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "cellXfs" { inCellXfs = false }
    }
}

private final class SheetParser: NSObject, XMLParserDelegate {
    private let sharedStrings: [String]
    private let styles: StylesParser.Styles
    private var rows: [(Int, [Int: String])] = []
    private var rowIndex = 0
    private var currentRow: [Int: String] = [:]
    private var nextColumn = 0
    private var currentColumn = 0
    private var currentType: String?
    private var currentStyleIndex: Int?
    private var currentValue = ""
    private var currentInline = ""
    private var inValue = false
    private var inInline = false
    private var captureInlineText = false

    init(sharedStrings: [String], styles: StylesParser.Styles) {
        self.sharedStrings = sharedStrings
        self.styles = styles
    }

    static func parse(_ data: Data, sharedStrings: [String], styles: StylesParser.Styles) -> [[String]] {
        let delegate = SheetParser(sharedStrings: sharedStrings, styles: styles)
        let xml = XMLParser(data: data)
        xml.delegate = delegate
        xml.parse()
        return delegate.rows.sorted { $0.0 < $1.0 }.map { _, cells in
            let maxCol = cells.keys.max() ?? -1
            guard maxCol >= 0 else { return [] }
            return (0...maxCol).map { cells[$0] ?? "" }
        }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "row":
            currentRow = [:]
            nextColumn = 0
            if let r = attributeDict["r"].flatMap(Int.init) {
                rowIndex = r - 1
            }
        case "c":
            currentColumn = columnIndex(attributeDict["r"]) ?? nextColumn
            nextColumn = currentColumn + 1
            currentType = attributeDict["t"]
            currentStyleIndex = attributeDict["s"].flatMap(Int.init)
            currentValue = ""
            currentInline = ""
        case "v":
            inValue = true
        case "is":
            inInline = true
        case "t":
            if inInline { captureInlineText = true }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inValue {
            currentValue += string
        } else if captureInlineText {
            currentInline += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "v":
            inValue = false
        case "t":
            captureInlineText = false
        case "is":
            inInline = false
        case "c":
            let value = resolveValue()
            if !value.isEmpty {
                currentRow[currentColumn] = value
            }
        case "row":
            rows.append((rowIndex, currentRow))
            rowIndex += 1
        default:
            break
        }
    }

    private func resolveValue() -> String {
        switch currentType {
        case "s":
            if let index = Int(currentValue.trimmingCharacters(in: .whitespacesAndNewlines)),
               index >= 0, index < sharedStrings.count {
                return sharedStrings[index]
            }
            return currentValue
        case "inlineStr":
            return currentInline
        case "str":
            return currentValue
        case "b":
            let trimmed = currentValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == "1" { return "TRUE" }
            if trimmed == "0" { return "FALSE" }
            return trimmed
        case "e":
            return currentValue
        default:
            let raw = currentValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return "" }
            if let style = currentStyleIndex, let format = dateFormat(forStyle: style),
               let serial = Double(raw) {
                return formatExcelDate(serial, format: format)
            }
            return raw
        }
    }

    private func columnIndex(_ reference: String?) -> Int? {
        guard let reference else { return nil }
        var value = 0
        var found = false
        for scalar in reference.unicodeScalars {
            let ch = scalar.value
            if ch >= 65 && ch <= 90 { // A-Z
                found = true
                value = value * 26 + Int(ch - 64)
            } else if ch >= 97 && ch <= 122 { // a-z
                found = true
                value = value * 26 + Int(ch - 96)
            } else {
                break
            }
        }
        return found ? value - 1 : nil
    }

    private func dateFormat(forStyle style: Int) -> String? {
        guard style >= 0, style < styles.cellFormats.count else { return nil }
        let numFmtId = styles.cellFormats[style]
        if let custom = styles.customFormats[numFmtId] {
            return Self.isDateFormat(custom) ? custom : nil
        }
        switch numFmtId {
        case 14...17, 22, 27...36, 50...58:
            return "yyyy-MM-dd"
        case 18...21, 45...47:
            return "HH:mm:ss"
        default:
            return nil
        }
    }

    private static func isDateFormat(_ code: String) -> Bool {
        var cleaned = ""
        var skipQuoted = false
        var skipBracket = false
        var previousBackslash = false
        for ch in code {
            if previousBackslash {
                previousBackslash = false
                continue
            }
            if ch == "\\" { previousBackslash = true; continue }
            if ch == "\"" { skipQuoted.toggle(); continue }
            if skipQuoted { continue }
            if ch == "[" { skipBracket = true; continue }
            if ch == "]" { skipBracket = false; continue }
            if skipBracket { continue }
            cleaned.append(ch)
        }
        let lower = cleaned.lowercased()
        if lower.contains("y") || lower.contains("d") || lower.contains("h") || lower.contains("s") {
            return true
        }
        return lower.contains("m") && (lower.contains("/") || lower.contains(":") || lower.contains("-"))
    }

    private func formatExcelDate(_ serial: Double, format: String) -> String {
        // Excel počítá dny od 1900-01-00 (s chybou přestupného roku), proto epoch 1899-12-30.
        let base = Date(timeIntervalSince1970: -2_209_161_600) // 1899-12-30 00:00 UTC
        let days = floor(serial)
        let fraction = serial - days
        let date = base.addingTimeInterval(days * 86_400 + fraction * 86_400)
        let lower = format.lowercased()
        let hasDate = lower.contains("y") || lower.contains("d")
        let hasTime = lower.contains("h") || lower.contains("s")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        if !hasDate && hasTime {
            formatter.dateFormat = "HH:mm:ss"
        } else if hasDate && hasTime {
            formatter.dateFormat = fraction == 0 ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        } else {
            formatter.dateFormat = "yyyy-MM-dd"
        }
        return formatter.string(from: date)
    }
}
