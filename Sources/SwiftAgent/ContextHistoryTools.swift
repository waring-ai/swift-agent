import Foundation

/// A read-only view captured for one round. The entries come from the conversation
/// supplied to the loop, so neither tool accepts an agent or conversation selector.
public struct ContextHistoryTools {
    let entries: ArraySlice<ContextEntry>

    /// Creates a reader over the supplied snapshot, retaining its entry numbers.
    public init(entries: ArraySlice<ContextEntry>) {
        self.entries = entries
    }

    private static let search = "search_context_history"
    private static let read = "read_context_history"
    static let names: Set<String> = [search, read]

    static let definitions = [
        AgentToolDefinition(
            name: search,
            description: "Search this conversation's full transcript for literal text, newest first. "
                + "Returns entry numbers and excerpts. Pass before to continue with older entries.",
            parameters: schema(["query": "string", "before": "integer"], required: "query"),
            isReadOnly: true
        ),
        AgentToolDefinition(
            name: read,
            description: "Read a transcript entry by number. Pass the returned offset to continue a long entry.",
            parameters: schema(["entry": "integer", "offset": "integer"], required: "entry"),
            isReadOnly: true
        )
    ]

    private static func schema(_ fields: [String: String], required: String) -> JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object(fields.mapValues { .object(["type": .string($0)]) }),
            "required": .array([.string(required)])
        ])
    }

    func call(_ name: String, arguments: JSONValue) -> String {
        guard let fields = arguments.objectValue else { return "ERROR: Expected a JSON object." }
        if name == Self.search {
            guard let query = fields["query"]?.stringValue,
                  !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return "ERROR: Supply a nonempty query."
            }
            guard case .int(let before) = fields["before"] ?? .int(entries.endIndex),
                  before >= entries.startIndex, before <= entries.endIndex else {
                return "ERROR: Invalid before entry number."
            }
            return excerpts(query: query, before: before)
        }

        guard case .int(let index) = fields["entry"], entries.indices.contains(index) else {
            return "ERROR: Unknown entry number."
        }
        let text = transcript(entries[index].message)
        guard case .int(let offset) = fields["offset"] ?? .int(0), offset >= 0,
              let start = text.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex) else {
            return "ERROR: Invalid character offset."
        }
        let end = text.index(start, offsetBy: 4000, limitedBy: text.endIndex) ?? text.endIndex
        let continuation = end == text.endIndex ? "" : "\n[Continue with offset \(offset + 4000)]"
        return String(text[start..<end]) + continuation
    }

    /// Reads a bounded page using Unicode scalar offsets, including inside large grapheme clusters.
    public func read(entry: Int, offset: Int = 0) -> String {
        guard entries.indices.contains(entry) else { return "ERROR: Unknown entry number." }
        let text = transcript(entries[entry].message).unicodeScalars
        guard offset >= 0, let start = text.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex) else {
            return "ERROR: Invalid scalar offset."
        }
        let page = text[start...].prefix(4000)
        let continuation = page.endIndex == text.endIndex ? "" : "\n[Continue with offset \(offset + 4000)]"
        return String(page) + continuation
    }

    /// Lists up to eight numbered excerpts newest first. A literal query restricts the results to matching entries.
    public func excerpts(query: String? = nil, before: Int? = nil) -> String {
        let before = before ?? entries.endIndex
        guard before >= entries.startIndex, before <= entries.endIndex else { return "ERROR: Invalid before entry number." }
        var results: [String] = []
        for index in entries[..<before].indices.reversed() {
            let message = entries[index].message
            let text = transcript(message)
            let scalars = text.unicodeScalars
            var start = scalars.startIndex
            if let query {
                guard let match = text.range(of: query, options: [.literal, .caseInsensitive]) else { continue }
                start = scalars.index(match.lowerBound, offsetBy: -64, limitedBy: scalars.startIndex) ?? start
            }
            let excerpt = String(scalars[start...].prefix(240))
            let role = String(message.role.unicodeScalars.prefix(32))
            results.append("[\(index)] \(role)\n\(excerpt)")
            if results.count == 8 { break }
        }
        return results.isEmpty ? "No matching entries." : results.joined(separator: "\n\n")
    }

    private func transcript(_ message: ChatMessage) -> String {
        var lines = [message.role, message.name, message.tool_call_id].compactMap { $0 }
        for part in message.parts ?? [] {
            switch part {
            case .text(let text):
                lines.append(text)
            case .image(let attachment), .file(let attachment):
                var label = [attachment.name, attachment.mimeType].compactMap { $0 }
                switch attachment.source {
                case .reference(let id): label.append(id)
                case .url(let url): label.append(url.absoluteString)
                case .data: break
                }
                lines.append("[attachment \(label.joined(separator: " "))]")
            }
        }
        for call in message.tool_calls ?? [] {
            lines.append("\(call.id) \(call.function.name)\n\(call.function.arguments)")
        }
        return lines.joined(separator: "\n")
    }
}
