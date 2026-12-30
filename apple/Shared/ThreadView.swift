import SwiftUI

/// The open conversation.
struct ThreadView: View {
    @Environment(ChatStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let chat: Chat
    var bottomInset: CGFloat = 0

    var body: some View {
        FollowingScroll(count: chat.messages.count, bottomInset: bottomInset) {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(chat.messages) { message in
                    MessageView(message: message, isLast: message.id == chat.messages.last?.id, isAnswering: store.isAnswering(chat.id)) { store.retry(chat.id) }
                        .transition(reduceMotion ? .opacity : message.role == .user ? .opacity.combined(with: .offset(y: 90)).combined(with: .scale(scale: 0.92, anchor: .bottomTrailing)) : .opacity)
                }
            }
            .animation(.spring(duration: 0.5, bounce: 0.2), value: chat.messages.count)
        }
    }
}

/// Follows the text as it grows, unless you scroll up to read.
struct FollowingScroll<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let count: Int // a new message always scrolls down
    var bottomInset: CGFloat = 0
    @ViewBuilder let content: Content
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isFollowing = true
    @State private var isTouching = false
    @State private var isAtEnd = true

    private struct Reading: Equatable { var isAtEnd: Bool; var height: CGFloat }

    /// A session arrives all at once and its pictures open up right after. Asking to scroll during that layout is lost, so this asks again until it's there.
    private func catchUp() {
        Task {
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(50))
                guard isFollowing, !isAtEnd, !isTouching else { return }
                position.scrollTo(edge: .bottom)
            }
        }
    }

    var body: some View {
        ScrollView {
            content
            .frame(maxWidth: Metrics.readingWidth, alignment: .leading)
            .padding(.horizontal, Metrics.margin)
            .padding(.top, 16).padding(.bottom, 64) // room for the head
            .frame(maxWidth: .infinity)
        }
        .contentMargins(.bottom, bottomInset, for: .scrollContent)
        .scrollPosition($position)
        .defaultScrollAnchor(.top, for: .alignment)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(isFollowing ? .bottom : .top, for: .sizeChanges)
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .onScrollPhaseChange { _, phase in isTouching = phase == .interacting || phase == .decelerating || phase == .tracking }
        .onScrollGeometryChange(for: Reading.self) { g in
            Reading(isAtEnd: g.visibleRect.maxY >= g.contentSize.height + g.contentInsets.bottom - 48, height: g.contentSize.height + g.contentInsets.bottom)
        } action: { old, new in
            if isTouching || old.height == new.height { isFollowing = new.isAtEnd }
            isAtEnd = new.isAtEnd
            guard isFollowing, old.height != new.height else { return }
            position.scrollTo(edge: .bottom)
            if !new.isAtEnd { catchUp() }
        }
        .onChange(of: count) {
            isFollowing = true
            position.scrollTo(edge: .bottom)
        }
        .overlay(alignment: .bottom) {
            Button {
                isFollowing = true
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) { position.scrollTo(edge: .bottom) }
            } label: {
                Image(systemName: "arrow.down").font(.body.weight(.medium)).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Jump to the latest message")
            .padding(.bottom, bottomInset + 12)
            .opacity(isFollowing ? 0 : 1)
            .scaleEffect(isFollowing && !reduceMotion ? 0.85 : 1)
            .allowsHitTesting(!isFollowing)
            .accessibilityHidden(isFollowing)
            .animation(.snappy(duration: 0.25), value: isFollowing)
        }
    }
}

struct MessageView: View {
    @Environment(ChatStore.self) private var store
    let message: Message
    let isLast: Bool
    let retry: () -> Void
    @State private var turns = 0

    init(message: Message, isLast: Bool, isAnswering: Bool = false, retry: @escaping () -> Void) {
        var message = message
        if isAnswering, isLast, message.role == .assistant { message.isLive = true } // the PC goes on, even when this app isn't connected to it right now
        (self.message, self.isLast, self.retry) = (message, isLast, retry)
    }

    var body: some View {
        if message.role == .user {
            VStack(alignment: .trailing, spacing: 8) {
                if let files = message.files { SentFiles(files: files) }
                if !message.content.isEmpty { Bubble(text: message.content) }
            }
            .padding(.leading, 48)
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            answer
        }
    }

    private var answer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !message.thinking.isEmpty { ThinkingView(message: message) }
            ForEach((message.searches ?? []).enumerated(), id: \.offset) { i, words in
                SearchLine(words: words, isLive: message.isLive && message.content.isEmpty && i == (message.searches?.count ?? 0) - 1)
            }
            if message.isLive, message.content.isEmpty, message.thinking.isEmpty, message.searches == nil { Waiting(since: message.started) }
            if !message.content.isEmpty { MarkdownView(text: message.content).textSelection(.enabled) }
            if message.wasStopped { Text("You stopped this answer.").font(.subheadline).foregroundStyle(Color.ink3) }
            if let error = message.error { ErrorCard(text: error, action: isLast ? retry : nil) }
            if !message.isLive {
                HStack(spacing: 4) {
                    if !message.content.isEmpty { CopyButton(text: message.content) }
                    if isLast, message.error == nil {
                        Button { turns += 1; retry() } label: {
                            Image(systemName: "arrow.clockwise").turns(on: turns).font(.footnote.weight(.medium)).foregroundStyle(Color.ink3)
                                .frame(width: Metrics.target, height: Metrics.target)
                        }
                        .buttonStyle(PressStyle(scale: 0.9))
                        .accessibilityLabel("Answer again")
                        .help("Answer again")
                    }
                }
                .padding(.leading, -12)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.25), value: message.isLive)
        .animation(.easeOut(duration: 0.25), value: message.searches)
    }
}

struct Bubble: View {
    let text: String
    var body: some View {
        Text(text)
            .textSelection(.enabled)
            .padding(.horizontal, Metrics.bubble.width).padding(.vertical, Metrics.bubble.height)
            .background(Color.bubble.mix(with: Palette.accent, by: 0.24), in: .rect(cornerRadius: 22))
    }
}

/// What it looked up on the web.
private struct SearchLine: View {
    let words: String
    let isLive: Bool

    var body: some View {
        Label {
            if isLive { Text(words).modifier(Shimmer()) } else { Text(words).foregroundStyle(Color.ink2) }
        } icon: { Image(systemName: "globe").foregroundStyle(isLive ? Palette.accent : Color.ink2).symbolEffect(.pulse, isActive: isLive) }
            .font(.subheadline)
            .accessibilityLabel("Searched the web: \(words)")
            .transition(.opacity)
    }
}

private struct Waiting: View {
    @Environment(ChatStore.self) private var store
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            Text(context.date.timeIntervalSince(since) > 6 ? "Still working on it. After a break, this can take a minute." : "Getting started…")
                .modifier(Shimmer())
                .frame(minHeight: 44)
        }
    }
}

private struct ThinkingView: View {
    @Environment(ChatStore.self) private var store
    let message: Message
    @State private var isOpen = false

    private var isThinking: Bool { message.isLive && message.content.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { withAnimation(.smooth(duration: 0.35)) { isOpen.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "lightbulb")
                        .foregroundStyle(isThinking ? Palette.accent : Color.ink2)
                        .symbolEffect(.pulse, isActive: isThinking)
                    if isThinking {
                        TimelineView(.periodic(from: message.thinkingStarted ?? message.started, by: 1)) { context in
                            let seconds = context.date.timeIntervalSince(message.thinkingStarted ?? message.started)
                            Text("Thinking… \(Self.format(seconds))")
                                .modifier(Shimmer())
                        }
                    } else {
                        Text("Thought for \(Self.format(message.thinkingSeconds ?? 0))")
                    }
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .monospacedDigit()
                .foregroundStyle(Color.ink2)
                .frame(minHeight: Metrics.target)
            }
            .buttonStyle(PressStyle(scale: 0.98))
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            if isOpen {
                Text(message.thinking.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.subheadline).lineSpacing(3)
                    .foregroundStyle(Color.ink2)
                    .textSelection(.enabled)
                    .padding(.leading, 16)
                    .overlay(alignment: .leading) { Capsule().fill(Color.white.opacity(0.22)).frame(width: 2) }
                    .padding(.bottom, 8)
                    .transition(.opacity)
            }
        }
    }

    static func format(_ seconds: Double) -> String {
        let s = max(1, Int(seconds.rounded()))
        return s < 60 ? "\(s)s" : "\(s / 60)m \(s % 60)s"
    }
}

/// Says what went wrong and offers the fix, right where it happened.
struct ErrorCard: View {
    let text: String
    var action: (() -> Void)?

    var body: some View {
        ViewThatFits(in: .vertical) {
            HStack(spacing: 16) { message; Spacer(minLength: 0); button }
            VStack(alignment: .leading, spacing: 12) { message; button }
        }
        .padding(.leading, 16).padding([.vertical, .trailing], 12)
        .background(Color.card, in: .rect(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Color.warning.opacity(0.4)) }
    }

    private var message: some View { Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true) }

    @ViewBuilder private var button: some View {
        if let action {
            Button(action: action) {
                Text("Try Again").font(.subheadline.weight(.medium)).padding(.horizontal, 16).frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .glassEffect(.control, in: .capsule)
            .fixedSize()
        }
    }
}
