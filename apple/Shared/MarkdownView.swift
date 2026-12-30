import SwiftUI

struct MarkdownView: View {
    let text: String

    var body: some View { BlockList(blocks: Markdown.parse(text)).tint(.linkBlue) }
}

private struct BlockList: View {
    let blocks: [Markdown.Block]
    var spacing: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            // Answers only grow at the end, so a block's position is its identity.
            ForEach(blocks.enumerated(), id: \.offset) { index, block in
                BlockView(block: block).equatable()
                    .modifier(SettleIn())
                    .padding(.top, index > 0 && block.isHeading ? 8 : 0)
            }
        }
    }
}

/// Each new part of an answer eases in as it starts.
private struct SettleIn: ViewModifier {
    @State private var isIn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.opacity(isIn ? 1 : 0).offset(y: isIn || reduceMotion ? 0 : 6)
            .onAppear { withAnimation(.smooth(duration: 0.4)) { isIn = true } }
    }
}

private extension Markdown.Block {
    var isHeading: Bool { if case .heading = self { true } else { false } }
}

private struct BlockView: View, Equatable {
    let block: Markdown.Block

    nonisolated static func == (a: Self, b: Self) -> Bool { a.block == b.block }

    var body: some View {
        switch block {
        case .paragraph(let text):
            InlineText(text)
        case .heading(let level, let text):
            InlineText(text)
                .font(level == 1 ? .title2.weight(.semibold) : level == 2 ? .title3.weight(.semibold) : .headline)
                .accessibilityAddTraits(.isHeader)
        case .code(let language, let text):
            CodeBlock(language: language, text: text)
        case .quote(let blocks):
            BlockList(blocks: blocks)
                .foregroundStyle(Color.ink2)
                .padding(.leading, 16)
                .overlay(alignment: .leading) { Capsule().fill(Color.white.opacity(0.22)).frame(width: 3) }
        case .list(let start, let items):
            ListBlock(start: start, items: items)
        case .table(let head, let alignments, let rows):
            TableBlock(head: head, alignments: alignments, rows: rows)
        case .rule:
            Divider()
        }
    }
}

private struct InlineText: View {
    private let text: AttributedString

    init(_ source: String) {
        var text = Markdown.inline(source)
        for run in text.runs where run.inlinePresentationIntent?.contains(.code) == true {
            text[run.range].backgroundColor = Color.bubble
        }
        self.text = text
    }

    var body: some View {
        Text(text).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
    }
}

private struct ListBlock: View {
    let start: Int?
    let items: [Markdown.Item]
    @ScaledMetric(relativeTo: .body) private var tick = 16

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 8) {
            ForEach(items.enumerated(), id: \.offset) { index, item in
                GridRow(alignment: .firstTextBaseline) {
                    marker(index, item).gridColumnAlignment(.trailing)
                    BlockList(blocks: item.blocks, spacing: 8).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.leading, 4)
    }

    @ViewBuilder private func marker(_ index: Int, _ item: Markdown.Item) -> some View {
        if let checked = item.checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(checked ? Color.linkBlue : Color.ink3)
                .accessibilityLabel(checked ? "Done" : "Not done")
        } else if let start {
            Text("\(start + index).").monospacedDigit().foregroundStyle(Color.ink3)
        } else {
            Text("•").foregroundStyle(Color.ink3)
        }
    }
}

private struct CodeBlock: View {
    let language: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language).font(.footnote).foregroundStyle(Color.ink3)
                Spacer()
                CopyButton(text: text, title: "Copy")
            }
            .padding(.leading, 16).padding(.trailing, 12).padding(.top, Metrics.header)
            ScrollView(.horizontal) {
                Text(colored).font(.callout.monospaced()).lineSpacing(3)
                    .fixedSize()
                    .padding(.horizontal, 16).padding(.top, Metrics.header).padding(.bottom, 16)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollIndicators(.hidden)
        }
        .background(Color.card, in: .rect(cornerRadius: 16))
    }

    private var colored: AttributedString {
        let out = NSMutableAttributedString(string: text)
        for (range, token) in Markdown.highlight(text, language: language) {
            out.addAttribute(.init("token"), value: token, range: range)
        }
        var result = AttributedString()
        out.enumerateAttribute(.init("token"), in: NSRange(location: 0, length: out.length)) { value, range, _ in
            var piece = AttributedString((text as NSString).substring(with: range))
            if let token = value as? Markdown.Token { piece.foregroundColor = Self.color(token) }
            result += piece
        }
        return result
    }

    private static func color(_ token: Markdown.Token) -> Color {
        switch token {
        case .comment: .ink3
        case .string: Color(hex: 0xA5D6A0)
        case .number: Color(hex: 0xF2C27B)
        case .keyword: Color(hex: 0xD3A6F5)
        case .call: Color(hex: 0x8FC7FF)
        }
    }
}

private struct TableBlock: View {
    let head: [String]
    let alignments: [Markdown.Alignment]
    let rows: [[String]]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            grid(stretch: true)
            ScrollView(.horizontal) { grid(stretch: false) }.scrollIndicators(.hidden)
        }
        .background(Color.card, in: .rect(cornerRadius: 16))
    }

    private func grid(stretch: Bool) -> some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { cells(head, stretch: stretch) }.fontWeight(.semibold).foregroundStyle(Color.ink2)
            ForEach(rows.enumerated(), id: \.offset) { _, row in
                Divider()
                GridRow { cells(row, stretch: stretch) }
            }
        }
        .font(.subheadline.monospacedDigit())
    }

    private func cells(_ row: [String], stretch: Bool) -> some View {
        ForEach(row.enumerated(), id: \.offset) { column, text in
            let alignment: Alignment = switch alignments[column] {
            case .leading: .leading
            case .center: .center
            case .trailing: .trailing
            }
            Group {
                if stretch { InlineText(text) } else { InlineText(text).frame(maxWidth: 260, alignment: alignment) }
            }
            .padding(.horizontal, 16).padding(.vertical, Metrics.bubble.height)
            .frame(maxWidth: .infinity, alignment: alignment)
        }
    }
}
