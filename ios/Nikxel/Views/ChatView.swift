import SwiftUI

struct ChatView: View {
    @State private var chat = ChatModel.shared
    @State private var app = AppModel.shared
    @State private var draft = ""
    @FocusState private var focused: Bool

    private let suggestions = [
        "What's on my day?",
        "What did I promise in my last meeting?",
        "Summarize this week's meetings",
        "Which tasks are due soon?",
    ]

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        intro
                        ForEach(Array(chat.turns.enumerated()), id: \.offset) { _, t in
                            MessageBubble(turn: t)
                        }
                        if let s = chat.streaming {
                            if s.isEmpty {
                                HStack(spacing: 10) {
                                    SpriteFrame(pose: .thinking).frame(width: 36, height: 36)
                                    Text("Thinking…").font(Theme.font(15)).foregroundStyle(Theme.muted)
                                }
                            } else {
                                MessageBubble(turn: ChatTurn(role: .assistant, text: s), live: true)
                            }
                        }
                        if let t = chat.toolStatus {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(t).font(Theme.font(14)).foregroundStyle(Theme.muted)
                            }
                        }
                        if let e = chat.error {
                            Label(e, systemImage: "exclamationmark.triangle").font(Theme.font(14)).foregroundStyle(Theme.red)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(16)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: chat.streaming) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: chat.turns.count) { _, _ in withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            }
            .background(Theme.paper)
            .safeAreaInset(edge: .bottom) { input }
            .navigationTitle("Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { chat.clear() } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel("New chat")
                        .disabled(chat.turns.isEmpty)
                }
            }
        }
    }

    @ViewBuilder private var intro: some View {
        if chat.turns.isEmpty && chat.streaming == nil {
            VStack(spacing: 12) {
                AnimatedSprite(pose: .idle).frame(width: 96, height: 96)
                Text("Ask me about your meetings, notes and day.")
                    .font(Theme.font(16, .semibold)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
                AISetupCard()
                FlowChips(items: suggestions) { s in chat.send(s) }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
        }
    }

    private var input: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message Nikxel", text: $draft, axis: .vertical)
                .font(Theme.font(16))
                .lineLimit(1...6)
                .focused($focused)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .onSubmit(send)
            Button {
                chat.isStreaming ? chat.stop() : send()
            } label: {
                Image(systemName: chat.isStreaming ? "stop.fill" : "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(draft.isEmpty && !chat.isStreaming ? Theme.faint : Theme.accent, in: Circle())
            }
            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty && !chat.isStreaming)
            .accessibilityLabel(chat.isStreaming ? "Stop" : "Send")
            .padding(5)
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(focused ? Theme.accent : Theme.line2))
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func send() {
        let t = draft
        draft = ""
        chat.send(t)
    }
}

struct MessageBubble: View {
    var turn: ChatTurn
    var live = false
    @State private var copied = false

    var body: some View {
        if turn.role == .user {
            HStack {
                Spacer(minLength: 48)
                Text(turn.text)
                    .font(Theme.font(16)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .textSelection(.enabled)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                MarkdownView(markdown: turn.text, compact: true)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.line))
                if !live {
                    // Replies get a Copy button (Mac 1.2.5).
                    Button {
                        UIPasteboard.general.string = turn.text
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(Theme.font(12, .semibold)).foregroundStyle(Theme.muted)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 6)
                }
            }
            .padding(.trailing, 28)
        }
    }
}

/// Wrapping suggestion chips.
struct FlowChips: View {
    var items: [String]
    var tap: (String) -> Void
    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(items, id: \.self) { s in
                Button { tap(s) } label: {
                    Text(s).font(Theme.font(14)).foregroundStyle(Theme.ink2)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Theme.card, in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.line))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? 320, subviews)
        return CGSize(width: proposal.width ?? 320, height: rows.last.map { $0.y + $0.h } ?? 0)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(b.width, subviews)
        for r in rows {
            var x = b.minX + (b.width - r.w) / 2
            for i in r.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: b.minY + r.y), proposal: .unspecified)
                x += s.width + spacing
            }
        }
    }
    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [(items: [Int], y: CGFloat, w: CGFloat, h: CGFloat)] {
        var rows: [(items: [Int], y: CGFloat, w: CGFloat, h: CGFloat)] = []
        var cur: [Int] = [], w: CGFloat = 0, h: CGFloat = 0, y: CGFloat = 0
        for i in subviews.indices {
            let s = subviews[i].sizeThatFits(.unspecified)
            if !cur.isEmpty, w + spacing + s.width > width {
                rows.append((cur, y, w, h)); y += h + spacing; cur = []; w = 0; h = 0
            }
            w += (cur.isEmpty ? 0 : spacing) + s.width; h = max(h, s.height); cur.append(i)
        }
        if !cur.isEmpty { rows.append((cur, y, w, h)) }
        return rows
    }
}
