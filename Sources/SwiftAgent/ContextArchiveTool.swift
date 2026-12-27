//
//  ContextArchiveTool.swift
//  SwiftAgent
//

import Foundation

/// A selection applies only after its successful tool result joins the conversation. Replaying
/// that result keeps plain message history and saved contexts independent of any live session.
enum ContextArchiveTool {
    static let name = "archive_context"

    static let definition = AgentToolDefinition(
        name: name,
        description: "Replace large, completed tool results with recoverable pointers on the next request. "
            + "Batch the archive IDs printed after results you no longer need. Keep useful conclusions in "
            + "your own notes. Editing early history can invalidate the prompt cache.",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "ids": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string")]),
                    "minItems": .int(1),
                    "uniqueItems": .bool(true)
                ])
            ]),
            "required": .array([.string("ids")]),
            "additionalProperties": .bool(false)
        ])
    )

    static let guidance = ContextSection(
        id: "self-managed-archive",
        kind: .instructions,
        title: "Working context",
        stability: .session,
        text: """
        You can use archive_context to release large results after finishing with them. \
        The meter estimates message tokens against the automatic archive threshold. \
        Original results remain available through read_context_history by call ID and search_context_history.
        """
    )

    // MARK: - Selection

    static func saving(for message: ChatMessage) -> Int? {
        guard message.role == "tool", message.name != name, message.name != AgentSkill.loadToolName,
              let id = message.tool_call_id, !id.isEmpty, !ArchiveCompactor.isPointer(message) else { return nil }
        return ArchiveCompactor.saving(archiving: message)
    }

    static func call(_ arguments: JSONValue, in messages: [ChatMessage]) -> String {
        guard let values = arguments["ids"]?.arrayValue, !values.isEmpty else {
            return "ERROR: Supply an array of archive IDs in ids."
        }
        let ids = values.compactMap(\.stringValue)
        let requested = Set(ids)
        guard requested.count == values.count else { return "ERROR: Use distinct string IDs." }

        let matches = messages.filter {
            $0.role == "tool" && requested.contains($0.tool_call_id ?? "")
        }
        guard matches.count == ids.count, Set(matches.compactMap(\.tool_call_id)) == requested,
              matches.allSatisfy({ saving(for: $0) != nil }) else {
            return "ERROR: Nothing archived. Use only unique archive IDs from completed, unarchived text results."
        }
        guard let data = try? JSONEncoder().encode(ids) else { return "ERROR: Could not record archive IDs." }
        return receipt + String(decoding: data, as: UTF8.self)
    }

    private static let receipt = "Archived tool results: "

    static func selections(in message: ChatMessage) -> [String] {
        guard message.role == "tool", message.name == name,
              let text = message.content, text.hasPrefix(receipt) else { return [] }
        let data = Data(text.dropFirst(receipt.count).utf8)
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    // MARK: - Model feedback

    static func meter(usage: ContextUsage, spend: Spend, round: Int, elapsed: Duration) -> String {
        var fields = ["round \(round)", "~\(usage.used)/\(usage.limit) message tokens"]
        if spend.promptTokens > 0 {
            fields.append("turn input \(spend.promptTokens) (cached \(spend.cachedPromptTokens))")
        }
        if spend.completionTokens > 0 { fields.append("output \(spend.completionTokens)") }
        if spend.priced, spend.unpricedCalls == 0 { fields.append(spend.costText) }
        fields.append(AgentLoop.formatDuration(elapsed))
        return "[Context | \(fields.joined(separator: " | "))]"
    }

    /// Keep annotations off the original results, including the receipts that drive replay.
    static func annotate(_ message: ChatMessage, meter: String?) -> ChatMessage {
        guard message.role == "tool" else { return message }
        var lines: [String] = []
        if let id = message.tool_call_id, let bytes = saving(for: message) {
            lines.append("[Archive ID \(id), saves ~\(bytes / 4) tokens]")
        }
        if let meter { lines.append(meter) }
        guard !lines.isEmpty else { return message }
        var annotated = message
        let suffix = "\n" + lines.joined(separator: "\n")
        if message.attachments.isEmpty {
            annotated.content = (message.content ?? "") + suffix
        } else {
            annotated.parts?.append(.text(suffix))
        }
        return annotated
    }
}
