import Foundation

/// A read-only view captured for one round. The entries come from the conversation
/// supplied to the loop, so neither tool accepts an agent or conversation selector.
public struct ContextHistoryTools: Sendable {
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
            description: "Search this conversation's full transcript, archived and summarized entries included, for "
                + "literal text, newest first. Returns entry numbers and excerpts. Pass terms to look up several "
                + "identifiers at once; an entry matches if it contains any of them. Pass before to continue with "
                + "older entries.",
            parameters: schema([
                "query": .object(["type": .string("string")]),
                "terms": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                "before": .object(["type": .string("integer")])
            ]),
            isReadOnly: true
        ),
        AgentToolDefinition(
            name: read,
            description: "Read a transcript entry by its number, or an archived tool result by its call id. "
                + "Pass the returned offset to continue a long entry.",
            parameters: schema([
                "entry": .object(["type": .string("integer")]),
                "id": .object(["type": .string("string")]),
                "offset": .object(["type": .string("integer")])
            ]),
            isReadOnly: true
        )
    ]

    private static func schema(_ properties: [String: JSONValue]) -> JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object(properties)
        ])
    }

    func call(_ name: String, arguments: JSONValue) -> String {
        guard let fields = arguments.objectValue else { return "ERROR: Expected a JSON object." }
        if name == Self.search {
            var terms = fields["terms"]?.arrayValue?.compactMap(\.stringValue) ?? []
            if let query = fields["query"]?.stringValue {
                terms.append(query)
            }
            terms = terms.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !terms.isEmpty else {
                return "ERROR: Supply a nonempty query or terms."
            }
            guard case .int(let before) = fields["before"] ?? .int(entries.endIndex),
                  before >= entries.startIndex, before <= entries.endIndex else {
                return "ERROR: Invalid before entry number."
            }
            return excerpts(terms: terms, before: before)
        }

        if let id = fields["id"]?.stringValue {
            guard let index = entries.indices.last(where: {
                entries[$0].message.role == "tool" && entries[$0].message.tool_call_id == id
            }) else {
                return "ERROR: No tool result has call id \(id)."
            }
            return page(of: index, offset: fields["offset"])
        }
        guard case .int(let index) = fields["entry"], entries.indices.contains(index) else {
            return "ERROR: Unknown entry number."
        }
        return page(of: index, offset: fields["offset"])
    }

    private func page(of index: Int, offset: JSONValue?) -> String {
        let text = transcript(entries[index].message)
        guard case .int(let offset) = offset ?? .int(0), offset >= 0,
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
        excerpts(terms: query.map { [$0] } ?? [], before: before)
    }

    /// Lists up to eight numbered excerpts newest first, of entries that contain any of `terms` literally, ignoring
    /// case. No terms lists every entry.
    public func excerpts(terms: [String], before: Int? = nil) -> String {
        let before = before ?? entries.endIndex
        guard before >= entries.startIndex, before <= entries.endIndex else { return "ERROR: Invalid before entry number." }
        var results: [String] = []
        for index in entries[..<before].indices.reversed() {
            let message = entries[index].message
            let text = transcript(message)
            let scalars = text.unicodeScalars
            var start = scalars.startIndex
            if !terms.isEmpty {
                let matches = terms.compactMap { text.range(of: $0, options: [.literal, .caseInsensitive]) }
                guard let match = matches.min(by: { $0.lowerBound < $1.lowerBound }) else { continue }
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
