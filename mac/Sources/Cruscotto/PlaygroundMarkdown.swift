import SwiftUI

/// Markdown renderer for Playground answers: headings, paragraphs, lists,
/// tables and fenced code with lightweight syntax highlighting. It does not
/// replace the Copilot renderer; that view stays exactly as it was.
struct PlaygroundMarkdownView: View {
    let text: String
    var enableArtifacts: Bool = false
    var artifactIDPrefix: String = "md"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.parse(text).enumerated()), id: \.offset) { blockIndex, block in
                switch block {
                case .heading(let content, let level):
                    Text(Self.inline(content))
                        .font(Theme.sans(level <= 1 ? 15.5 : level == 2 ? 13.5 : 12.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .paragraph(let content):
                    Text(Self.inline(content))
                        .font(Theme.sans(12.5))
                        .foregroundStyle(Theme.text)
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .quote(let content):
                    HStack(alignment: .top, spacing: 8) {
                        Rectangle()
                            .fill(Theme.border)
                            .frame(width: 2)
                        Text(Self.inline(content))
                            .font(Theme.sans(12))
                            .foregroundStyle(Theme.muted)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                case .code(let code, let language, let closed):
                    if enableArtifacts,
                       let artifact = PlaygroundArtifact.make(
                           source: code,
                           language: language,
                           id: "\(artifactIDPrefix)-\(blockIndex)",
                           closed: closed
                       ) {
                        PlaygroundArtifactCard(artifact: artifact)
                    } else {
                        PlaygroundCodeBlock(code: code, language: language)
                    }
                case .list(let items, let ordered):
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text(ordered ? "\(index + 1)." : "•")
                                    .font(Theme.sans(12, weight: ordered ? .medium : .regular))
                                    .foregroundStyle(Theme.muted2)
                                    .frame(width: ordered ? 20 : 10, alignment: .trailing)
                                Text(Self.inline(item))
                                    .font(Theme.sans(12.5))
                                    .foregroundStyle(Theme.text)
                                    .lineSpacing(2)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                case .table(let header, let rows):
                    table(header: header, rows: rows)
                }
            }
        }
    }

    private func table(header: [String], rows: [[String]]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        Text(Self.inline(cell))
                            .font(Theme.sans(11.5, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Divider().overlay(Theme.border)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(0..<header.count, id: \.self) { column in
                            Text(Self.inline(column < row.count ? row[column] : ""))
                                .font(Theme.sans(11.5))
                                .foregroundStyle(Theme.text2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(10)
        }
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.deep)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Theme.borderSoft, lineWidth: 1)
        )
    }

    // MARK: Parsing

    private enum Block {
        case heading(String, Int)
        case paragraph(String)
        case quote(String)
        case code(String, String?, Bool)
        case list([String], Bool)
        case table([String], [[String]])
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|"), trimmed.contains("-") else { return false }
        return trimmed.allSatisfy { "|-: ".contains($0) }
    }

    private static func splitRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func listMatch(_ line: String) -> (String, Bool)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
            return (String(trimmed.dropFirst(2)), false)
        }
        if let dot = trimmed.firstIndex(of: "."),
           trimmed[..<dot].allSatisfy({ $0.isNumber }),
           !trimmed[..<dot].isEmpty {
            let after = trimmed.index(after: dot)
            if after < trimmed.endIndex, trimmed[after] == " " {
                return (String(trimmed[trimmed.index(after: after)...]), true)
            }
        }
        return nil
    }

    private static func headingMatch(_ line: String) -> (String, Int)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("#") else { return nil }
        var count = 0
        for character in trimmed {
            if character == "#" { count += 1 } else { break }
        }
        guard count > 0, count <= 6 else { return nil }
        let rest = trimmed.dropFirst(count)
        guard rest.first == " " else { return nil }
        return (String(rest.drop(while: { $0 == " " })), count)
    }

    private static func startsBlock(_ lines: [String], _ index: Int) -> Bool {
        let line = lines[index]
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed.hasPrefix("```") { return true }
        if headingMatch(line) != nil || listMatch(line) != nil { return true }
        if trimmed.hasPrefix("> ") { return true }
        if trimmed.hasPrefix("|"), index + 1 < lines.count, isTableSeparator(lines[index + 1]) { return true }
        return false
    }

    private static func parse(_ text: String) -> [Block] {
        let lines = text.components(separatedBy: "\n")
        var blocks: [Block] = []
        var index = 0
        while index < lines.count {
            let raw = lines[index]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                index += 1
                continue
            }
            if trimmed.hasPrefix("```") {
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                index += 1
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[index])
                    index += 1
                }
                let closed = index < lines.count
                if closed { index += 1 }
                blocks.append(.code(code.joined(separator: "\n"), language.isEmpty ? nil : language, closed))
                continue
            }
            if let (content, level) = headingMatch(raw) {
                blocks.append(.heading(content, level))
                index += 1
                continue
            }
            if trimmed.hasPrefix("|"), index + 1 < lines.count, isTableSeparator(lines[index + 1]) {
                let header = splitRow(raw)
                index += 2
                var rows: [[String]] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.isEmpty || !candidate.contains("|") { break }
                    rows.append(splitRow(lines[index]))
                    index += 1
                }
                blocks.append(.table(header, rows))
                continue
            }
            if let firstItem = listMatch(raw) {
                var items: [String] = [firstItem.0]
                let ordered = firstItem.1
                index += 1
                while index < lines.count, let next = listMatch(lines[index]), next.1 == ordered {
                    items.append(next.0)
                    index += 1
                }
                blocks.append(.list(items, ordered))
                continue
            }
            if trimmed.hasPrefix("> ") {
                var quote: [String] = []
                while index < lines.count {
                    let line = lines[index].trimmingCharacters(in: .whitespaces)
                    guard line.hasPrefix("> ") else { break }
                    quote.append(String(line.dropFirst(2)))
                    index += 1
                }
                blocks.append(.quote(quote.joined(separator: " ")))
                continue
            }
            var paragraph: [String] = [raw]
            index += 1
            while index < lines.count, !startsBlock(lines, index) {
                paragraph.append(lines[index])
                index += 1
            }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
        }
        return blocks
    }

    // MARK: Inline + highlighting

    private static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    static func highlighted(_ code: String) -> AttributedString {
        let pattern = #"(?<comment>//.*$|#.*$)|(?<string>"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|`(?:[^`\\]|\\.)*`)|(?<number>\b\d+(?:\.\d+)?\b)|(?<keyword>\b(?:func|let|var|if|else|for|while|return|import|struct|class|enum|switch|case|default|break|continue|true|false|nil|def|from|as|in|try|except|with|lambda|None|True|False|self|async|await|const|function|export|new|typeof|null|undefined|public|private|static|void|int|str|float|bool)\b)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
            return AttributedString(code)
        }
        let ns = code as NSString
        var result = AttributedString()

        func append(_ string: String, color: Color) {
            var piece = AttributedString(string)
            piece.font = Theme.code(10.5)
            piece.foregroundColor = color
            result.append(piece)
        }

        let matches = regex.matches(in: code, range: NSRange(location: 0, length: ns.length))
        var cursor = 0
        for match in matches {
            let range = match.range
            if range.location > cursor {
                append(ns.substring(with: NSRange(location: cursor, length: range.location - cursor)), color: Theme.text2)
            }
            let token = ns.substring(with: range)
            if match.range(withName: "comment").location != NSNotFound {
                append(token, color: Theme.muted2)
            } else if match.range(withName: "string").location != NSNotFound {
                append(token, color: Theme.success)
            } else if match.range(withName: "number").location != NSNotFound {
                append(token, color: Theme.warning)
            } else if match.range(withName: "keyword").location != NSNotFound {
                append(token, color: Theme.primary)
            } else {
                append(token, color: Theme.text2)
            }
            cursor = range.location + range.length
        }
        if cursor < ns.length {
            append(ns.substring(from: cursor), color: Theme.text2)
        }
        return result
    }
}

/// Fenced code block with an optional language label and lightweight
/// highlighting. Shared by the Markdown renderer and the artifact card.
struct PlaygroundCodeBlock: View {
    let code: String
    let language: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let language, !language.isEmpty {
                Text(language)
                    .font(Theme.code(9))
                    .foregroundStyle(Theme.muted2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.deep.opacity(0.7))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(PlaygroundMarkdownView.highlighted(code))
                    .font(Theme.code(10.5))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Theme.deep)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Theme.borderSoft, lineWidth: 1)
        )
    }
}
