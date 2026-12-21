//
//  ChatMessage+ToolAttachments.swift
//  SwiftAgent
//
//  Tool results can carry images and files, but not every endpoint accepts
//  them there: OpenAI's Chat Completions takes only text in a tool message.
//  A backend for such an endpoint moves them into a user message that
//  follows the round's results, which every vision model can read.
//

import Foundation

extension Array where Element == ChatMessage {
    /// The messages with each tool result's images and files moved into a user message after the results of the
    /// same round, for an endpoint whose tool messages carry only text.
    ///
    /// Each tool message keeps its text, with a line saying what was moved; the user message names the call each
    /// attachment came from. Tool messages stay together after the assistant message that made the calls, as
    /// providers require. Messages without such attachments come back unchanged.
    public func movingToolAttachmentsToUserMessages() -> [ChatMessage] {
        guard contains(where: { $0.role == "tool" && !$0.attachments.isEmpty }) else { return self }
        var moved: [ChatMessage] = []
        moved.reserveCapacity(count + 1)
        var pending: [ChatContentPart] = []

        for message in self {
            if message.role != "tool", !pending.isEmpty {
                moved.append(ChatMessage(role: "user", parts: pending))
                pending = []
            }
            guard message.role == "tool", let parts = message.parts, !message.attachments.isEmpty else {
                moved.append(message)
                continue
            }
            let attachments = parts.filter { $0.attachment != nil }
            let source = Self.source(of: message)
            let noun = attachments.count == 1 ? "attachment" : "attachments"
            let note = "[\(attachments.count) \(noun) sent in the next user message]"
            let text = parts.compactMap(\.text).filter { !$0.isEmpty }
            var stripped = message
            stripped.parts = [.text((text + [note]).joined(separator: "\n"))]
            moved.append(stripped)
            pending.append(.text("Returned by \(source):"))
            pending.append(contentsOf: attachments)
        }
        if !pending.isEmpty {
            moved.append(ChatMessage(role: "user", parts: pending))
        }
        return moved
    }

    private static func source(of message: ChatMessage) -> String {
        let name = message.name.map { "the \($0) tool" } ?? "a tool"
        guard let id = message.tool_call_id, !id.isEmpty else { return name }
        return "\(name) (call \(id))"
    }
}
