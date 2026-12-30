import Foundation
import Testing
@testable import LocalAI

struct ChatListTests {
    private func day(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

    @Test func groupsByDayAcrossMidnight() {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = .gmt
        let now = day("2026-12-29T00:10:00Z")
        let dates = ["2026-12-28T23:59:00Z", "2026-12-29T00:05:00Z", "2026-12-23T12:00:00Z", "2026-12-22T12:00:00Z", "2025-12-22T12:00:00Z"].map(day)
        let days = Days.sorted(dates, now: now, calendar: utc) { $0 }
        #expect(days.map(\.name).prefix(3) == ["Today", "Yesterday", "This Week"])
        #expect(days.count == 5)
        #expect(days.flatMap(\.items).map(\.place) == [0, 1, 2, 3, 4])
        #expect(days[4].name.contains("2025"))
    }

    @Test func previewReadsLikeText() {
        var chat = Chat(title: "Plan")
        chat.messages = [Message(role: .user, content: "hi"), Message(role: .assistant, content: "Here's a **plan**.\n\n## Saturday\n- Walk\n- Lunch\n1. Sleep")]
        #expect(chat.lastWords == "Here's a plan. · Walk · Lunch · Sleep")
        chat.messages = []
        #expect(chat.lastWords == "Photo or file")
    }
}
