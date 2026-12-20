import SwiftUI
import AppKit
#if canImport(LumichatCore)
import LumichatCore
#endif

/// Vykresluje bloky z MarkdownParseru. Inline formátování (**tučné**, `kód`, [odkaz](url), *kurzíva*)
/// se převádí na AttributedString bez dalších závislostí.
/// Equatable podle obsahu: při pouhé změně velikosti okna (animace sidebaru)
/// SwiftUI tělo přeskočí a znovu jen rozloží text, místo aby markdown parsovalo
/// pro každou viditelnou zprávu v každém snímku animace.
struct MarkdownTextView: View, Equatable {
    let markdown: String

    static func == (lhs: MarkdownTextView, rhs: MarkdownTextView) -> Bool {
        lhs.markdown == rhs.markdown
    }

    private static let pathRegex = try? NSRegularExpression(pattern: #"(^|[\s:(`])((?:/Users/|~/)[^\s)]+)"#)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(MarkdownParser.parse(markdown).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .paragraph(let text):
            Text(Self.attributed(text))
                .textSelection(.enabled)
        case .heading(let level, let text):
            Text(Self.attributed(text))
                .font(level <= 2 ? .title3.weight(.semibold) : .headline)
                .padding(.top, level <= 2 ? 6 : 2)
                .textSelection(.enabled)
        case .code(let language, let code):
            CodeBlockView(language: language, code: code)
        case .listItem(let indent, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•").foregroundStyle(.secondary)
                Text(Self.attributed(text)).textSelection(.enabled)
            }
            .padding(.leading, CGFloat(indent * 14))
        case .orderedItem(let index, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(index).").foregroundStyle(.secondary).monospacedDigit()
                Text(Self.attributed(text)).textSelection(.enabled)
            }
        case .blockquote(let text):
            MarkdownBlockquoteView(text: text)
        case .thematicBreak:
            Divider()
        case .table(let headers, let alignments, let rows):
            MarkdownTableView(headers: headers, alignments: alignments, rows: rows)
        }
    }

    static func attributed(_ markdown: String) -> AttributedString {
        var result = AttributedString()
        var plainRun = ""
        let characters = Array(markdown)
        var index = 0

        func flushPlain() {
            guard !plainRun.isEmpty else { return }
            let text = plainRun
            plainRun = ""
            // Absolutní cesty k souborům (/Users/…, ~/…) se kreslí jako klikací odkazy
            // (schéma lumichat-file://) – náhled souboru řeší MessageRowView přes openURL.
            let nsText = text as NSString
            guard let regex = Self.pathRegex else {
                result += AttributedString(text)
                return
            }
            var cursor = 0
            for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
                let pathRange = match.range(at: 2)
                guard pathRange.location != NSNotFound else { continue }
                var end = pathRange.location + pathRange.length
                while end > pathRange.location,
                      ".,;:!?".contains(nsText.substring(with: NSRange(location: end - 1, length: 1))) {
                    end -= 1
                }
                guard end > pathRange.location else { continue }
                if pathRange.location > cursor {
                    result += AttributedString(nsText.substring(with: NSRange(location: cursor, length: pathRange.location - cursor)))
                }
                let path = nsText.substring(with: NSRange(location: pathRange.location, length: end - pathRange.location))
                var segment = AttributedString(path)
                if let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                   let url = URL(string: "lumichat-file://" + encoded) {
                    segment.link = url
                }
                result += segment
                cursor = end
            }
            if cursor < nsText.length {
                result += AttributedString(nsText.substring(with: NSRange(location: cursor, length: nsText.length - cursor)))
            }
        }
        func findClosing(from start: Int, marker: String) -> Int? {
            let markerChars = Array(marker)
            guard start + markerChars.count <= characters.count else { return nil }
            var position = start
            while position + markerChars.count <= characters.count {
                if Array(characters[position..<(position + markerChars.count)]) == markerChars {
                    return position
                }
                position += 1
            }
            return nil
        }

        while index < characters.count {
            let character = characters[index]
            if character == "*", index + 1 < characters.count, characters[index + 1] == "*",
               let closing = findClosing(from: index + 2, marker: "**") {
                flushPlain()
                var segment = AttributedString(String(characters[(index + 2)..<closing]))
                segment.font = .body.weight(.bold)
                result += segment
                index = closing + 2
            } else if character == "*", let closing = findClosing(from: index + 1, marker: "*") {
                flushPlain()
                var segment = AttributedString(String(characters[(index + 1)..<closing]))
                segment.font = .body.italic()
                result += segment
                index = closing + 1
            } else if character == "`", let closing = findClosing(from: index + 1, marker: "`") {
                flushPlain()
                var segment = AttributedString(String(characters[(index + 1)..<closing]))
                segment.font = .system(.body, design: .monospaced)
                result += segment
                index = closing + 1
            } else if character == "[",
                      let bracket = findClosing(from: index + 1, marker: "]("),
                      let paren = findClosing(from: bracket + 2, marker: ")") {
                flushPlain()
                let label = String(characters[(index + 1)..<bracket])
                let urlString = String(characters[(bracket + 2)..<paren])
                var segment = AttributedString(label)
                if let url = URL(string: urlString) {
                    segment.link = url
                }
                result += segment
                index = paren + 1
            } else {
                plainRun.append(character)
                index += 1
            }
        }
        flushPlain()
        return result
    }
}

/// Citace jako zvýrazněná karta v barvách Lumichatu: svislý akcent, kompaktní
/// odstavce a odrážky s čitelným textem a tlačítko pro zkopírování celého obsahu.
private struct MarkdownBlockquoteView: View {
    let text: String
    @Environment(ChatViewModel.self) private var viewModel

    private enum Group {
        case paragraph(String)
        case bullets([String])
    }

    private var copied: Bool { viewModel.copiedCode == text }

    private var groups: [Group] {
        var result: [Group] = []
        var paragraph: [String] = []
        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            result.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph.removeAll()
        }
        for rawLine in text.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                flushParagraph()
            } else if let bullet = Self.bulletText(trimmed) {
                flushParagraph()
                if !result.isEmpty, case .bullets(var existing) = result[result.count - 1] {
                    existing.append(bullet)
                    result[result.count - 1] = .bullets(existing)
                } else {
                    result.append(.bullets([bullet]))
                }
            } else {
                paragraph.append(trimmed)
            }
        }
        flushParagraph()
        return result
    }

    private static func bulletText(_ line: String) -> String? {
        for marker in ["• ", "- ", "* ", "+ "] where line.hasPrefix(marker) {
            return String(line.dropFirst(marker.count))
        }
        return nil
    }

    private var quoteTextColor: Color {
        Color.primary.opacity(0.88)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(LumichatTheme.indigo.opacity(0.85))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Spacer()
                    Button {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(text, forType: .string)
                        viewModel.markCodeCopied(text)
                    } label: {
                        Label(copied ? "Zkopírováno" : "Kopírovat", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(copied ? Color.green : LumichatTheme.indigo)
                    }
                    .buttonStyle(.borderless)
                    .help("Zkopírovat citaci")
                }
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    switch group {
                    case .paragraph(let content):
                        Text(MarkdownTextView.attributed(content))
                            .foregroundStyle(quoteTextColor)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                    case .bullets(let items):
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                                HStack(alignment: .firstTextBaseline, spacing: 7) {
                                    Text("•")
                                        .foregroundStyle(LumichatTheme.indigo.opacity(0.8))
                                    Text(MarkdownTextView.attributed(item))
                                        .foregroundStyle(quoteTextColor)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .padding(.vertical, 7)
        .background(
            LumichatTheme.indigo.opacity(0.065),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(LumichatTheme.indigo.opacity(0.14))
        )
    }
}

/// Tabulka (GFM): zvýrazněná hlavička, střídající se řádky a pruhy mezi sloupci.
/// Sloupce se dělí rovnoměrně o dostupnou šířku, text v buňkách se zalamuje.
private struct MarkdownTableView: View {
    let headers: [String]
    let alignments: [MarkdownTableAlignment]
    let rows: [[String]]

    var body: some View {
        VStack(spacing: 0) {
            row(headers, isHeader: true, shaded: false)
            if !rows.isEmpty {
                contentDivider()
                ForEach(Array(rows.enumerated()), id: \.offset) { index, cells in
                    row(cells, isHeader: false, shaded: index.isMultiple(of: 2))
                    if index < rows.count - 1 { contentDivider() }
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func row(_ cells: [String], isHeader: Bool, shaded: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { column, cell in
                if column > 0 {
                    Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1)
                }
                Text(MarkdownTextView.attributed(cell))
                    .font(isHeader ? .body.weight(.semibold) : .body)
                    .multilineTextAlignment(textAlignment(column))
                    .frame(maxWidth: .infinity, alignment: frameAlignment(column))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .textSelection(.enabled)
            }
        }
        .background(isHeader ? Color.primary.opacity(0.09) : shaded ? Color.primary.opacity(0.05) : Color.clear)
    }

    private func contentDivider() -> some View {
        Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
    }

    private func columnAlignment(_ column: Int) -> MarkdownTableAlignment {
        column < alignments.count ? alignments[column] : .left
    }

    private func frameAlignment(_ column: Int) -> Alignment {
        switch columnAlignment(column) {
        case .center: return .center
        case .right: return .trailing
        case .left: return .leading
        }
    }

    private func textAlignment(_ column: Int) -> TextAlignment {
        switch columnAlignment(column) {
        case .center: return .center
        case .right: return .trailing
        case .left: return .leading
        }
    }
}

/// Blok kódu s kopírováním – po kliknutí se na chvíli ukáže „Zkopírováno“ jako potvrzení.
private struct CodeBlockView: View {
    let language: String?
    let code: String
    @Environment(ChatViewModel.self) private var viewModel

    private var copied: Bool { viewModel.copiedCode == code }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(language ?? "kód")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(code, forType: .string)
                    viewModel.markCodeCopied(code)
                } label: {
                    Label(copied ? "Zkopírováno" : "Kopírovat", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(copied ? Color.green : Color.primary)
                }
                .buttonStyle(.borderless)
            }
            // Bloky „text“ jsou próza (zadání ke zkopírování) – zalomit je na šířku
            // okna, aby dlouhé řádky nebyly useknuté za vodorovným posuvníkem.
            // Skutečný kód dál posouvá vodorovně, zalomení by rozbilo zarovnání.
            if language?.lowercased() == "text" {
                Text(code)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(code)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08)))
    }
}
