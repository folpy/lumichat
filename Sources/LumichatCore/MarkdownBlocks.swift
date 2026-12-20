import Foundation

/// Lehký parser Markdownu na bloky. Vykreslování (včetně inline formátování) řeší UI vrstva.
/// Cíleně pokrývá to, co LLM vracejí nejčastěji: odstavce, nadpisy, seznamy, citace, kódové bloky, tabulky.
public enum MarkdownTableAlignment: Equatable, Sendable {
    case left, center, right
}

public enum MarkdownBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case code(language: String?, code: String)
    case listItem(indent: Int, text: String)
    case orderedItem(index: Int, text: String)
    case blockquote(String)
    case thematicBreak
    case table(headers: [String], alignments: [MarkdownTableAlignment], rows: [[String]])
}

public enum MarkdownParser {
    public static func parse(_ markdown: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraphLines: [String] = []
        var inFence = false
        var fenceLanguage: String?
        var fenceLines: [String] = []

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            blocks.append(.paragraph(paragraphLines.joined(separator: "\n")))
            paragraphLines.removeAll()
        }
        func flushFence() {
            blocks.append(.code(language: fenceLanguage, code: fenceLines.joined(separator: "\n")))
            fenceLines.removeAll()
            fenceLanguage = nil
            inFence = false
        }

        let lines = markdown.components(separatedBy: "\n")
        var lineIndex = 0
        while lineIndex < lines.count {
            let rawLine = lines[lineIndex]
            lineIndex += 1
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine

            if inFence {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    flushFence()
                } else {
                    fenceLines.append(line)
                }
                continue
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushParagraph()
                inFence = true
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                fenceLanguage = lang.isEmpty ? nil : lang
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            // Tabulka: řádek s „|“ a hned další řádek jako oddělovač sloupců (|---|---|).
            // Bez oddělovače zůstává obyčejný odstavec, ať se běžný text s „|“ nerozbije.
            if let headers = tableCells(trimmed), lineIndex < lines.count,
               let alignments = tableAlignments(lines[lineIndex]), alignments.count == headers.count {
                flushParagraph()
                lineIndex += 1 // oddělovač sloupců
                var rows: [[String]] = []
                while lineIndex < lines.count {
                    let rowLine = lines[lineIndex]
                    let row = rowLine.hasSuffix("\r") ? String(rowLine.dropLast()) : rowLine
                    guard let cells = tableCells(row) else { break }
                    lineIndex += 1
                    rows.append(normalizedRow(cells, count: headers.count))
                }
                blocks.append(.table(headers: headers, alignments: alignments, rows: rows))
                continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                blocks.append(.thematicBreak)
                continue
            }

            if let (level, text) = heading(trimmed) {
                flushParagraph()
                blocks.append(.heading(level: level, text: text))
                continue
            }

            if trimmed.hasPrefix("> ") || trimmed == ">" {
                flushParagraph()
                var quoteLines: [String] = [trimmed.hasPrefix("> ") ? String(trimmed.dropFirst(2)) : ""]
                // Souvislé citace (i s prázdnými řádky „>“) patří do jednoho bloku,
                // aby se vykreslily jako jeden svislý pruh, ne jako hromada útržků.
                while lineIndex < lines.count {
                    let nextRaw = lines[lineIndex]
                    let nextLine = nextRaw.hasSuffix("\r") ? String(nextRaw.dropLast()) : nextRaw
                    let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                    guard nextTrimmed.hasPrefix("> ") || nextTrimmed == ">" else { break }
                    quoteLines.append(nextTrimmed.hasPrefix("> ") ? String(nextTrimmed.dropFirst(2)) : "")
                    lineIndex += 1
                }
                while quoteLines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                    quoteLines.removeFirst()
                }
                while quoteLines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                    quoteLines.removeLast()
                }
                blocks.append(.blockquote(quoteLines.joined(separator: "\n")))
                continue
            }

            if let (indent, text) = unorderedListItem(line) {
                flushParagraph()
                blocks.append(.listItem(indent: indent, text: text))
                continue
            }

            if let (index, text) = orderedListItem(trimmed) {
                flushParagraph()
                blocks.append(.orderedItem(index: index, text: text))
                continue
            }

            paragraphLines.append(line)
        }

        if inFence { flushFence() }
        flushParagraph()
        return blocks
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        var level = 0
        for character in line {
            if character == "#" { level += 1 } else { break }
        }
        guard (1...6).contains(level) else { return nil }
        let rest = String(line.dropFirst(level))
        guard rest.hasPrefix(" ") else { return nil }
        return (level, rest.trimmingCharacters(in: .whitespaces))
    }

    private static func unorderedListItem(_ line: String) -> (indent: Int, text: String)? {
        let indent = line.prefix(while: { $0 == " " }).count
        let rest = String(line.dropFirst(indent))
        for marker in ["- ", "* ", "+ "] where rest.hasPrefix(marker) {
            return (indent / 2, String(rest.dropFirst(marker.count)))
        }
        return nil
    }

    /// Buňky řádku tabulky, nebo nil, když řádek žádné „|“ neobsahuje.
    /// Escapované „\|“ patří do buňky, ne jako oddělovač.
    private static func tableCells(_ line: String) -> [String]? {
        var content = line.trimmingCharacters(in: .whitespaces)
        guard content.contains("|") else { return nil }
        if content.hasPrefix("|") { content = String(content.dropFirst()) }
        if content.hasSuffix("|"), !content.hasSuffix("\\|") { content = String(content.dropLast()) }
        var cells: [String] = []
        var current = ""
        let characters = Array(content)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count, characters[index + 1] == "|" {
                current.append("|")
                index += 2
            } else if character == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                index += 1
            } else {
                current.append(character)
                index += 1
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    /// Zarovnání sloupců z oddělovače (|---|:---:|---:|), nebo nil, když to oddělovač není.
    private static func tableAlignments(_ line: String) -> [MarkdownTableAlignment]? {
        let stripped = line.hasSuffix("\r") ? String(line.dropLast()) : line
        guard let cells = tableCells(stripped), !cells.isEmpty else { return nil }
        var alignments: [MarkdownTableAlignment] = []
        for cell in cells {
            var rest = cell
            let leadingColon = rest.hasPrefix(":")
            if leadingColon { rest = String(rest.dropFirst()) }
            let trailingColon = rest.hasSuffix(":")
            if trailingColon { rest = String(rest.dropLast()) }
            guard !rest.isEmpty, rest.allSatisfy({ $0 == "-" }) else { return nil }
            alignments.append(leadingColon && trailingColon ? .center : trailingColon ? .right : .left)
        }
        return alignments
    }

    private static func normalizedRow(_ cells: [String], count: Int) -> [String] {
        var row = Array(cells.prefix(count))
        while row.count < count { row.append("") }
        return row
    }

    private static func orderedListItem(_ line: String) -> (index: Int, text: String)? {
        var digits = ""
        for character in line {
            if character.isNumber { digits.append(character) } else { break }
        }
        guard !digits.isEmpty, let number = Int(digits) else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return (number, String(rest.dropFirst(2)))
    }
}
