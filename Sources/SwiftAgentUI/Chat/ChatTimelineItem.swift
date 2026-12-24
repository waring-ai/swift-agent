//
//  ChatTimelineItem.swift
//  SwiftAgentUI
//
//  A conversation as the person sees it: what they and the agent said, the
//  tools the agent used in between, and notices for summaries and host
//  updates. Tool results become the outcome of the calls they answer, and
//  entries compaction folded away stay, since the person still remembers
//  saying them.
//

import SwiftAgent

/// One thing a chat shows: a message, a run of tool calls, or a notice.
public struct ChatTimelineItem: Sendable, Equatable, Identifiable {
    // MARK: - Nested types

    public enum Content: Sendable, Equatable {
        /// Something the person said.
        case user(text: String, attachments: [ChatAttachment])
        /// Something the agent said.
        case assistant(text: String)
        /// The tool calls the agent made between two messages, in order.
        case tools([ChatToolStep])
        /// Earlier messages were summarized for the agent; `folded` counts the entries the summary stands for.
        case summary(text: String, folded: Int)
        /// A message the host placed in the conversation, such as a change it describes.
        case notice(title: String, text: String)
    }

    // MARK: - Properties

    public var id: String
    public var content: Content
    /// Whether compaction folded this away, so the agent no longer sees it as it is.
    public var isFolded: Bool

    // MARK: - Init

    public init(id: String, content: Content, isFolded: Bool = false) {
        self.id = id
        self.content = content
        self.isFolded = isFolded
    }

    // MARK: - Building

    /// `context`'s conversation as chat items, in order.
    public static func items(in context: AgentContext) -> [ChatTimelineItem] {
        items(in: context.entries)
    }

    /// `entries` as chat items, in order. A tool result becomes the outcome of the call it answers; consecutive
    /// rounds of calls with no message between them become one item.
    public static func items(in entries: [ContextEntry]) -> [ChatTimelineItem] {
        let results = resultsByCallID(in: entries)
        let folded = foldedCounts(in: entries)
        var items: [ChatTimelineItem] = []

        for entry in entries {
            let isFolded = !entry.isActive
            switch entry.kind {
            case .user:
                let text = entry.message.content?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let attachments = entry.message.attachments
                guard !text.isEmpty || !attachments.isEmpty else { continue }
                items.append(ChatTimelineItem(
                    id: entry.id,
                    content: .user(text: text, attachments: attachments),
                    isFolded: isFolded
                ))
            case .assistant:
                if let text = entry.message.content?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    items.append(ChatTimelineItem(id: entry.id, content: .assistant(text: text), isFolded: isFolded))
                }
                let steps = (entry.message.tool_calls ?? []).map { call in
                    ChatToolStep(
                        call: call,
                        result: results[call.id].map { $0.message.content ?? "" },
                        attachments: results[call.id]?.message.attachments ?? [],
                        helpers: (results[call.id]?.delegation ?? []).map { ChatHelper(run: $0) }
                    )
                }
                guard !steps.isEmpty else { continue }
                if let last = items.last, case .tools(let previous) = last.content, last.isFolded == isFolded {
                    items[items.count - 1].content = .tools(previous + steps)
                } else {
                    items.append(ChatTimelineItem(id: "\(entry.id).tools", content: .tools(steps), isFolded: isFolded))
                }
            case .summary:
                items.append(ChatTimelineItem(
                    id: entry.id,
                    content: .summary(text: summaryText(of: entry.message), folded: folded[entry.id] ?? 0),
                    isFolded: isFolded
                ))
            case .update:
                let section = entry.section
                items.append(ChatTimelineItem(
                    id: entry.id,
                    content: .notice(
                        title: section?.title ?? section?.id ?? "Update",
                        text: entry.message.content ?? ""
                    ),
                    isFolded: isFolded
                ))
            case .toolResult, .other:
                continue
            }
        }
        return items
    }

    // MARK: - Helpers

    private static func resultsByCallID(in entries: [ContextEntry]) -> [String: ContextEntry] {
        var results: [String: ContextEntry] = [:]
        for entry in entries where entry.kind == .toolResult {
            if let callID = entry.message.tool_call_id {
                results[callID] = entry
            }
        }
        return results
    }

    private static func foldedCounts(in entries: [ContextEntry]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for entry in entries {
            if case .summarized(let summaryID?) = entry.state {
                counts[summaryID, default: 0] += 1
            }
        }
        return counts
    }

    private static func summaryText(of message: ChatMessage) -> String {
        let content = message.content ?? ""
        guard content.hasPrefix(LLMSummaryCompactor.checkpointHeader) else { return content }
        return content.dropFirst(LLMSummaryCompactor.checkpointHeader.count)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
