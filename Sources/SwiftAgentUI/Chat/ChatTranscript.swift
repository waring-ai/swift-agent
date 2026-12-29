//
//  ChatTranscript.swift
//  SwiftAgentUI
//
//  A conversation as a person reads it, newest at the bottom and kept in
//  view as it grows: messages, the tools used between them, and quiet
//  notices for summaries and host updates.
//

import SwiftAgent
import SwiftUI

/// A scrolling chat of timeline items, following the newest, with an optional footer after the last item.
public struct ChatTranscript<Footer: View>: View {
    private let items: [ChatTimelineItem]
    private let isWorking: Bool
    private let showsToolActivity: Bool
    private let footer: Footer

    @Environment(\.chatToolSelection) private var toolSelection

    /// `isWorking` shows a typing indicator after the items while no tool call is running.
    public init(
        items: [ChatTimelineItem],
        isWorking: Bool = false,
        showsToolActivity: Bool = true,
        @ViewBuilder footer: () -> Footer
    ) {
        self.items = items
        self.isWorking = isWorking
        self.showsToolActivity = showsToolActivity
        self.footer = footer()
    }

    public var body: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                ScrollView {
                    ChatTimelineList(
                        items: items,
                        isWorking: isWorking,
                        showsToolActivity: showsToolActivity,
                        footer: footer
                    )
                    .frame(minHeight: toolSelection == nil ? nil : max(0, viewport.size.height - 1), alignment: .top)
                    .background {
                        if let toolSelection {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { toolSelection.wrappedValue = nil }
                                .accessibilityHidden(true)
                        }
                    }
                    .background(
                        GeometryReader { content in
                            Color.clear.preference(
                                key: ChatScrollMetricsKey.self,
                                value: ChatScrollMetrics(
                                    offset: content.frame(in: .named(Self.space)).minY,
                                    height: content.size.height
                                )
                            )
                        }
                    )
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottom)
                }
                .coordinateSpace(name: Self.space)
                .onPreferenceChange(ChatScrollMetricsKey.self) { metrics in
                    follower.update(metrics, viewport: viewport.size.height)
                }
                .overlay(alignment: .bottom) {
                    if !follower.isFollowing {
                        jumpButton(proxy)
                    }
                }
            }
            .onAppear {
                proxy.scrollTo(Self.bottom, anchor: .bottom)
            }
            .onChange(of: selectedToolID) { [selectedToolID] current in
                // A finished turn replaces live UUIDs with the call IDs stored in the conversation.
                if current == nil, let selectedToolID, toolSelection?.wrappedValue == selectedToolID {
                    toolSelection?.wrappedValue = nil
                }
            }
            .onChange(of: scrollKey) { _ in
                // A message the person just sent comes into view wherever they had scrolled to.
                if case .user? = items.last?.content {
                    follower.resume()
                }
                if follower.isFollowing {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(Self.bottom, anchor: .bottom)
                    }
                } else {
                    follower.hasUnseen = true
                }
            }
        }
    }

    private var selectedToolID: ChatToolStep.ID? {
        guard showsToolActivity, let id = toolSelection?.wrappedValue else { return nil }
        let present = items.contains { item in
            guard case .tools(let steps) = item.content else { return false }
            return steps.contains { step in
                step.id == id || step.helpers.contains { helper in helper.steps.contains { $0.id == id } }
            }
        }
        return present ? id : nil
    }

    private func jumpButton(_ proxy: ScrollViewProxy) -> some View {
        Button {
            follower.resume()
            withAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo(Self.bottom, anchor: .bottom)
            }
        } label: {
            Label(follower.hasUnseen ? "New messages" : "Latest", systemImage: "arrow.down")
                .font(.callout.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .floatingSurface(cornerRadius: 14)
        }
        .buttonStyle(.plain)
        .padding(.bottom, 10)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .help("Scroll to the newest message and keep following")
    }

    // MARK: - Helpers

    @State private var follower = ChatScrollFollower()

    private static var bottom: String { "chat.bottom" }
    private static var space: String { "chat.scroll" }

    /// Changes whenever the transcript grows, so it scrolls to the newest.
    private var scrollKey: ScrollKey {
        var steps = 0
        if case .tools(let running)? = items.last?.content {
            steps = running.count
        }
        return ScrollKey(count: items.count, lastID: items.last?.id, steps: steps, isWorking: isWorking)
    }

    private struct ScrollKey: Equatable {
        var count: Int
        var lastID: String?
        var steps: Int
        var isWorking: Bool
    }
}

/// Where the transcript's content sits in its scroll view.
struct ChatScrollMetrics: Equatable {
    /// The top of the content relative to the top of the visible area; negative once scrolled down.
    var offset: CGFloat
    var height: CGFloat
}

private struct ChatScrollMetricsKey: PreferenceKey {
    static let defaultValue = ChatScrollMetrics(offset: 0, height: 0)

    static func reduce(value: inout ChatScrollMetrics, nextValue: () -> ChatScrollMetrics) {
        value = nextValue()
    }
}

/// Whether the transcript keeps the newest message in view. It stops when the person scrolls up from the end and
/// starts again when they scroll back to it. The content growing is not scrolling, so a long reply arriving does not
/// stop it.
struct ChatScrollFollower: Equatable {
    /// How close to the end counts as being at it.
    static let threshold: CGFloat = 48

    private(set) var isFollowing = true
    /// Whether something arrived while not following.
    var hasUnseen = false
    private var last: ChatScrollMetrics?

    mutating func update(_ metrics: ChatScrollMetrics, viewport: CGFloat) {
        defer { last = metrics }
        guard let last, metrics.offset != last.offset else { return }
        // Content shorter than the view is always at its end.
        let distance = metrics.height + metrics.offset - viewport
        let isAtEnd = metrics.height <= viewport || distance <= Self.threshold
        if isAtEnd {
            resume()
        } else if metrics.offset > last.offset {
            // Scrolled towards the top. Moving down, as following the end does, never stops following.
            isFollowing = false
        }
    }

    mutating func resume() {
        isFollowing = true
        hasUnseen = false
    }
}

extension ChatTranscript where Footer == EmptyView {
    public init(items: [ChatTimelineItem], isWorking: Bool = false, showsToolActivity: Bool = true) {
        self.init(items: items, isWorking: isWorking, showsToolActivity: showsToolActivity) { EmptyView() }
    }

    /// `context`'s conversation, read-only.
    public init(context: AgentContext, showsToolActivity: Bool = true) {
        self.init(items: ChatTimelineItem.items(in: context), showsToolActivity: showsToolActivity)
    }

    /// A conversation's entries, read-only, such as a replay's at its position.
    public init(entries: [ContextEntry], isWorking: Bool = false, showsToolActivity: Bool = true) {
        self.init(items: ChatTimelineItem.items(in: entries), isWorking: isWorking, showsToolActivity: showsToolActivity)
    }
}

/// The transcript's items without the scroll view.
struct ChatTimelineList<Footer: View>: View {
    let items: [ChatTimelineItem]
    let isWorking: Bool
    let showsToolActivity: Bool
    let footer: Footer

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(visibleItems) { item in
                ChatTimelineRow(item: item)
            }
            if showsTypingIndicator {
                HStack {
                    ChatTypingIndicator()
                    Spacer()
                }
            }
            footer
        }
        .padding(16)
    }

    private var visibleItems: [ChatTimelineItem] {
        guard !showsToolActivity else { return items }
        return items.filter {
            if case .tools = $0.content { return false }
            return true
        }
    }

    private var showsTypingIndicator: Bool {
        guard isWorking else { return false }
        guard showsToolActivity, case .tools(let steps)? = items.last?.content else { return true }
        return !steps.contains { $0.state == .running }
    }
}

/// One timeline item in the view that suits it.
struct ChatTimelineRow: View {
    let item: ChatTimelineItem

    var body: some View {
        switch item.content {
        case .user(let text, let attachments):
            ChatMessageBubble(text: text, role: .user, attachments: attachments)
        case .assistant(let text):
            ChatMessageBubble(text: text, role: .assistant)
        case .tools(let steps):
            HStack(spacing: 0) {
                ChatToolActivity(steps: steps)
                Spacer(minLength: 60)
            }
        case .summary(let text, let folded):
            ChatSummaryNotice(text: text, folded: folded)
        case .notice(let title, let text):
            ChatNotice(title: title, text: text)
        }
    }
}

/// A divider saying earlier messages were summarized for the agent, opening into the summary.
struct ChatSummaryNotice: View {
    let text: String
    let folded: Int

    @State private var isExpanded = false

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                rule
                Button {
                    isExpanded.toggle()
                } label: {
                    Label(folded > 0 ? "Earlier messages summarized for the agent" : "Conversation summarized",
                          systemImage: "rectangle.compress.vertical")
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("The agent now sees a summary in place of the messages above; you still see them all.")
                rule
            }
            if isExpanded {
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: 560, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var rule: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.25))
            .frame(height: 1)
    }
}

/// A centred line for something the host placed in the conversation.
struct ChatNotice: View {
    let title: String
    let text: String

    var body: some View {
        Label(title, systemImage: "info.circle")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .help(text)
    }
}

/// Three pulsing dots, for an agent that is working on a reply.
public struct ChatTypingIndicator: View {
    public init() {}

    public var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3) { index in
                    Circle()
                        .frame(width: 7, height: 7)
                        .opacity(0.3 + 0.7 * max(0, sin(time * 5 - Double(index) * 0.7)))
                }
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.secondary.opacity(0.1), in: Capsule())
        .accessibilityLabel("Working")
    }
}

// MARK: - Previews

#Preview("Transcript") {
    ChatTranscript(context: InspectorSamples.context)
        .frame(width: 640, height: 720)
}
