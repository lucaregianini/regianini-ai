import SwiftUI

struct ChatRow: View {
    @Environment(ChatStore.self) private var store
    let chat: Chat

    var body: some View {
        HStack(spacing: 8) {
            Text(chat.title).lineLimit(1)
            Spacer(minLength: 0)
            if store.isAnswering(chat.id) {
                Circle().fill(Palette.accent).frame(width: 8, height: 8).accessibilityLabel("Answering")
            }
        }
        .contentShape(.rect)
    }
}

extension [Chat] {
    func matching(_ query: String) -> [Chat] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return self }
        return filter { $0.title.localizedStandardContains(query) || $0.messages.contains { $0.content.localizedStandardContains(query) } }
    }
}

// MARK: - Days and previews

enum Days {
    struct Day<Item> { let name: String; var items: [(place: Int, item: Item)] }

    /// Groups what is already newest first into Today, Yesterday, the last week, and months.
    static func sorted<Item>(_ items: [Item], from first: Int = 0, now: Date = .now, calendar: Calendar = .current, date: (Item) -> Date) -> [Day<Item>] {
        var days: [Day<Item>] = []
        for (place, item) in zip(first..., items.sorted { date($0) > date($1) }) {
            let name = name(date(item), now: now, calendar: calendar)
            if days.last?.name == name { days[days.count - 1].items.append((place, item)) } else { days.append(Day(name: name, items: [(place, item)])) }
        }
        return days
    }

    static func name(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let ago = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if ago <= 0 { return "Today" }
        if ago == 1 { return "Yesterday" }
        if ago < 7 { return "This Week" }
        return calendar.isDate(date, equalTo: now, toGranularity: .year) ? date.formatted(.dateTime.month(.wide)) : date.formatted(.dateTime.month(.wide).year())
    }

    static func time(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let ago = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if ago <= 1 { return date.formatted(date: .omitted, time: .shortened) }
        return ago < 7 ? date.formatted(.dateTime.weekday(.abbreviated)) : date.formatted(.dateTime.day().month(.abbreviated))
    }
}

extension Chat {
    /// The start of the last answer, without the formatting marks.
    var lastWords: String {
        guard let last = messages.last(where: { !$0.content.isEmpty }) else { return messages.last?.error ?? "Photo or file" }
        let lines = last.content.prefix(600).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in !["#", "|", "```", "---"].contains { line.hasPrefix($0) } }
            .map { $0.replacing(/^([-*>]|\d+\.)\s+/, with: "") }.filter { !$0.isEmpty }
        let text = String(lines.joined(separator: " · ").prefix(200))
        return (try? AttributedString(markdown: text)).map { String($0.characters) } ?? text
    }
}
