import Foundation

/// Lehký parser Markdownu na bloky. Vykreslování (včetně inline formátování) řeší UI vrstva.
/// Cíleně pokrývá to, co LLM vracejí nejčastěji: odstavce, nadpisy, seznamy, citace, kódové bloky.
public enum MarkdownBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case code(language: String?, code: String)
    case listItem(indent: Int, text: String)
    case orderedItem(index: Int, text: String)
    case blockquote(String)
    case thematicBreak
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

        for rawLine in markdown.components(separatedBy: "\n") {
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
                let text = trimmed.hasPrefix("> ") ? String(trimmed.dropFirst(2)) : ""
                blocks.append(.blockquote(text))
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
