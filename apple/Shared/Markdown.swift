import Foundation

/// Splits an answer into blocks. Same rules as web/markdown.js, and the same tests.
nonisolated enum Markdown {
    struct Item: Equatable, Sendable { var checked: Bool?; var blocks: [Block] }

    enum Block: Equatable, Sendable {
        case paragraph(String)
        case heading(Int, String)
        case code(language: String, text: String)
        case quote([Block])
        case list(start: Int?, items: [Item]) // start is nil for bullets
        case table(head: [String], alignments: [Alignment], rows: [[String]])
        case rule
    }

    enum Alignment: Equatable, Sendable { case leading, center, trailing }

    static func parse(_ text: String) -> [Block] {
        var lines = text.replacing("\r\n", with: "\n").replacing("\t", with: "    ")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // A lone dash at the end is a bullet that is still being written.
        if lines.count > 1, let last = lines.last, ["-", "*", "+"].contains(last.trimmingCharacters(in: .whitespaces)) { lines.removeLast() }
        return parse(lines)
    }

    private static func parse(_ lines: [String]) -> [Block] {
        var out: [Block] = [], i = 0
        while i < lines.count {
            let line = lines[i]
            if isBlank(line) { i += 1; continue }

            if let fence = fence(line) {
                var body: [String] = []
                let indent = indent(line)
                i += 1
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.count >= fence.length, t.allSatisfy({ $0 == fence.mark }) { i += 1; break }
                    body.append(String(lines[i].dropFirst(min(indent, Self.indent(lines[i])))))
                    i += 1
                }
                out.append(.code(language: fence.language, text: body.joined(separator: "\n")))
            } else if let heading = heading(line) {
                out.append(heading); i += 1
            } else if isRule(line) {
                out.append(.rule); i += 1
            } else if quote(line) != nil {
                var body: [String] = []
                while i < lines.count, !isBlank(lines[i]), let q = quote(lines[i]) { body.append(q); i += 1 }
                out.append(.quote(parse(body)))
            } else if isTable(lines, i) {
                let head = cells(line)
                let marks = cells(lines[i + 1])
                let alignments = head.indices.map { c -> Alignment in
                    guard c < marks.count, marks[c].hasSuffix(":") else { return .leading }
                    return marks[c].hasPrefix(":") ? .center : .trailing
                }
                var rows: [[String]] = []
                i += 2
                while i < lines.count, !isBlank(lines[i]), lines[i].contains("|") {
                    let row = cells(lines[i])
                    rows.append(head.indices.map { $0 < row.count ? row[$0] : "" })
                    i += 1
                }
                out.append(.table(head: head, alignments: alignments, rows: rows))
            } else if let first = bullet(line) {
                out.append(list(lines, &i, first: first))
            } else {
                var body = [line]
                i += 1
                while i < lines.count, !isBlank(lines[i]), !startsBlock(lines, i) { body.append(lines[i]); i += 1 }
                out.append(.paragraph(body.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")))
            }
        }
        return out
    }

    private static func list(_ lines: [String], _ i: inout Int, first: Bullet) -> Block {
        let base = first.indent
        var items: [Item] = []
        while i < lines.count, let b = bullet(lines[i]), b.indent >= base, b.indent <= base + 1,
              (b.number == nil) == (first.number == nil), !isRule(lines[i]) {
            var body = [b.text]
            i += 1
            while i < lines.count {
                let l = lines[i]
                if isBlank(l) {
                    var n = i + 1
                    while n < lines.count, isBlank(lines[n]) { n += 1 }
                    if n < lines.count, indent(lines[n]) > base + 1 { body.append(""); i += 1; continue }
                    i = n
                    break
                }
                if indent(l) > base + 1 { body.append(String(l.dropFirst(min(indent(l), b.contentIndent)))); i += 1; continue }
                if startsBlock(lines, i) || body.last == "" { break }
                body.append(l.trimmingCharacters(in: .whitespaces))
                i += 1
            }
            var checked: Bool?
            if let task = body[0].prefixMatch(of: /\[([ xX])\]\s+/) {
                checked = task.1 != " "
                body[0] = String(body[0][task.range.upperBound...])
            }
            items.append(Item(checked: checked, blocks: parse(body)))
        }
        return .list(start: first.number, items: items)
    }

    // MARK: Line tests

    private struct Bullet { let indent: Int; let contentIndent: Int; let number: Int?; let text: String }

    private static func isBlank(_ s: String) -> Bool { s.allSatisfy(\.isWhitespace) }
    private static func indent(_ s: String) -> Int { s.prefix { $0 == " " }.count }

    private static func fence(_ s: String) -> (mark: Character, length: Int, language: String)? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard indent(s) < 4, let mark = t.first, mark == "`" || mark == "~" else { return nil }
        let length = t.prefix { $0 == mark }.count
        let rest = t.dropFirst(length)
        guard length >= 3, !rest.contains("`") else { return nil }
        return (mark, length, rest.split(separator: " ").first.map(String.init) ?? "")
    }

    private static func heading(_ s: String) -> Block? {
        guard indent(s) < 4, let m = s.wholeMatch(of: /\s*(#{1,6})\s+(.*?)\s*#*\s*/) else { return nil }
        return .heading(m.1.count, String(m.2))
    }

    private static func isRule(_ s: String) -> Bool {
        let t = s.filter { !$0.isWhitespace }
        guard indent(s) < 4, t.count >= 3, let c = t.first, "-*_".contains(c) else { return false }
        return t.allSatisfy { $0 == c }
    }

    private static func quote(_ s: String) -> String? {
        let t = s.drop { $0 == " " }
        guard indent(s) < 4, t.first == ">" else { return nil }
        let rest = t.dropFirst()
        return String(rest.first == " " ? rest.dropFirst() : rest)
    }

    private static func bullet(_ s: String) -> Bullet? {
        let lead = indent(s)
        let t = s.dropFirst(lead)
        guard let space = t.firstIndex(of: " ") else { return nil }
        let marker = t[..<space]
        var number: Int?
        if marker.count > 1 {
            guard marker.count <= 10, let end = marker.last, end == "." || end == ")", marker.dropLast().allSatisfy(\.isASCII), let n = Int(marker.dropLast()), n >= 0 else { return nil }
            number = n
        } else {
            guard let c = marker.first, "-*+".contains(c) else { return nil }
        }
        return Bullet(indent: lead, contentIndent: lead + marker.count + 1, number: number, text: String(t[space...].drop { $0 == " " }))
    }

    private static func isTable(_ lines: [String], _ i: Int) -> Bool {
        guard lines[i].contains("|"), i + 1 < lines.count, lines[i + 1].contains("|"), lines[i + 1].contains("-") else { return false }
        return cells(lines[i + 1]).allSatisfy { cell in
            let dashes = cell.drop { $0 == ":" }
            return cell.contains("-") && dashes.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }

    private static func startsBlock(_ lines: [String], _ i: Int) -> Bool {
        let l = lines[i]
        return fence(l) != nil || heading(l) != nil || isRule(l) || quote(l) != nil || bullet(l) != nil || isTable(lines, i)
    }

    private static func cells(_ line: String) -> [String] {
        var out: [String] = [], cell = "", inCode = false, escaped = false
        var t = line.trimmingCharacters(in: .whitespaces)[...]
        if t.first == "|" { t = t.dropFirst() }
        for c in t {
            if escaped { if c != "|" { cell.append("\\") }; cell.append(c); escaped = false; continue }
            if c == "\\" { escaped = true; continue }
            if c == "`" { inCode.toggle() }
            if c == "|", !inCode { out.append(cell.trimmingCharacters(in: .whitespaces)); cell = ""; continue }
            cell.append(c)
        }
        if escaped { cell.append("\\") }
        if !isBlank(cell) { out.append(cell.trimmingCharacters(in: .whitespaces)) }
        return out
    }

    // MARK: Inline styles

    /// Bold, italics, code and links. Only web and mail links stay tappable, and images are never loaded.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        var out = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        for run in out.runs {
            if run.imageURL != nil { out[run.range].imageURL = nil }
            if let link = run.link, !isSafe(link) { out[run.range].link = nil }
        }
        let plain = String(out.characters)
        for match in plain.matches(of: /https?:\/\/[^\s<>]*[^\s<>.,:;"')\]*_]/) {
            let start = plain.distance(from: plain.startIndex, to: match.range.lowerBound)
            let from = out.index(out.startIndex, offsetByCharacters: start)
            let range = from..<out.index(from, offsetByCharacters: match.0.count)
            if out[range].runs.allSatisfy({ $0.link == nil }) { out[range].link = URL(string: String(match.0)) }
        }
        return out
    }

    private static func isSafe(_ url: URL) -> Bool { ["http", "https", "mailto"].contains(url.scheme?.lowercased()) }

    // MARK: Code colors

    enum Token: Sendable { case comment, string, number, keyword, call }

    private static let words = Set("""
    and as async await break case catch class const continue def default defer del do elif else enum except export extends extension false False final finally fn for foreach from func function global guard if impl import in init interface is lambda let match mod mut namespace new nil None not null of or override package pass private protocol public pub raise return self some static struct super switch this throw throws trait true True try type typeof union use using var void where while with yield echo fi then done esac select SELECT FROM WHERE INSERT INTO UPDATE DELETE CREATE TABLE JOIN LEFT ON GROUP BY ORDER LIMIT AND OR NOT NULL AS SET VALUES
    """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let hashLanguages: Set = ["py", "python", "sh", "bash", "zsh", "shell", "yaml", "yml", "ruby", "rb", "toml", "ini", "r", "perl", "make", "makefile", "dockerfile", "powershell", "ps1", "conf"]
    private static let plainLanguages: Set = ["", "text", "txt", "plain", "plaintext", "markdown", "md"]

    static func highlight(_ code: String, language: String) -> [(NSRange, Token)] {
        let language = language.lowercased()
        guard !plainLanguages.contains(language), code.utf16.count < 40_000 else { return [] }
        let comment = hashLanguages.contains(language) ? #"#[^\n]*"#
            : ["sql", "lua", "haskell"].contains(language) ? #"--[^\n]*"#
            : ["html", "xml", "svg"].contains(language) ? #"<!--[\s\S]*?-->"#
            : #"//[^\n]*|/\*[\s\S]*?(?:\*/|$)"#
        let pattern = "(\(comment))" + #"|("""[\s\S]*?(?:"""|$)|"(?:\\.|[^"\\\n])*"?|'(?:\\.|[^'\\\n])*'?|`(?:\\.|[^`\\])*`?)|(\b\d[\w.]*\b)|([A-Za-z_$][\w$]*)(?=(\s*\()?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let source = code as NSString
        return regex.matches(in: code, range: NSRange(location: 0, length: source.length)).compactMap { m in
            func has(_ g: Int) -> Bool { m.range(at: g).location != NSNotFound }
            let token: Token? = has(1) ? .comment : has(2) ? .string : has(3) ? .number
                : words.contains(source.substring(with: m.range)) ? .keyword : has(5) ? .call : nil
            return token.map { (m.range, $0) }
        }
    }
}
