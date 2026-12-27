//
//  AgentContext.swift
//  SwiftAgent
//
//  An agent's context as the parts it is made of: the prompt as named
//  sections, each either literal text or a template with parameters, and the
//  conversation as entries (see ContextEntry.swift). The loop renders the
//  sections into the system message as before, and describes the context in
//  the request's metadata, so clients that can carry it (such as Agent
//  Portal's) can analyse what fills an agent's context and which template
//  version produced it. The description never reaches the HTTP wire.
//

import Foundation

/// A prompt template: text with `{name}` placeholders. `key` names the
/// template across versions (`"master.memories"`); `version` is the host's own
/// label, when it keeps one. Only placeholders naming a parameter are
/// replaced, so other braces in the text, such as a JSON example, stay as
/// written.
public struct PromptTemplate: Sendable, Equatable, Hashable, Codable {
    public var key: String
    public var version: String?
    public var text: String

    public init(key: String, version: String? = nil, text: String) {
        self.key = key
        self.version = version
        self.text = text
    }

    /// The text with every placeholder that names a parameter replaced by its
    /// value, and where each value landed, in UTF-8 bytes of the result.
    public func render(_ parameters: [ContextParameter]) -> (text: String, placements: [ParameterPlacement]) {
        var values: [String: String] = [:]
        for parameter in parameters where values[parameter.name] == nil { values[parameter.name] = parameter.value }
        var output = ""
        var placements: [ParameterPlacement] = []
        var bytes = 0
        var rest = text[...]
        while let open = rest.firstIndex(of: "{") {
            let literal = rest[..<open]
            output += literal
            bytes += literal.utf8.count
            let afterOpen = rest.index(after: open)
            if let close = rest[afterOpen...].firstIndex(of: "}"),
               case let name = String(rest[afterOpen..<close]), Self.isName(name), let value = values[name] {
                output += value
                placements.append(ParameterPlacement(name: name, start: bytes, length: value.utf8.count))
                bytes += value.utf8.count
                rest = rest[rest.index(after: close)...]
            } else {
                output += "{"
                bytes += 1
                rest = rest[afterOpen...]
            }
        }
        output += rest
        return (output, placements)
    }

    /// The parameter names the text refers to, in order of first use.
    public var placeholders: [String] {
        var names: [String] = []
        var rest = text[...]
        while let open = rest.firstIndex(of: "{") {
            let afterOpen = rest.index(after: open)
            guard let close = rest[afterOpen...].firstIndex(of: "}") else { break }
            let name = String(rest[afterOpen..<close])
            if Self.isName(name), !names.contains(name) { names.append(name) }
            rest = Self.isName(name) ? rest[rest.index(after: close)...] : rest[afterOpen...]
        }
        return names
    }

    static func isName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, first == "_" || CharacterSet.letters.contains(first) else { return false }
        return name.unicodeScalars.allSatisfy { $0 == "_" || $0 == "." || $0 == "-" || CharacterSet.alphanumerics.contains($0) }
    }
}

/// A value bound into a section. `items` counts the entries of a list value
/// (memories, files), so analytics can say how many there were as well as
/// how long they ran.
public struct ContextParameter: Sendable, Equatable, Hashable, Codable {
    public var name: String
    public var value: String
    public var items: Int?

    public init(name: String, value: String, items: Int? = nil) {
        self.name = name
        self.value = value
        self.items = items
    }

    public static func text(_ name: String, _ value: String) -> ContextParameter {
        ContextParameter(name: name, value: value)
    }

    /// A list, already formatted item by item, joined with `separator`.
    public static func list(_ name: String, _ items: [String], separator: String = "\n") -> ContextParameter {
        ContextParameter(name: name, value: items.joined(separator: separator), items: items.count)
    }
}

/// Where a parameter's value sits in its section's rendered text, in UTF-8 bytes.
public struct ParameterPlacement: Sendable, Equatable, Hashable, Codable {
    public var name: String
    public var start: Int
    public var length: Int

    public init(name: String, start: Int, length: Int) {
        self.name = name
        self.start = start
        self.length = length
    }
}

/// One part of an agent's prompt: literal text, or a template with its
/// parameters rendered in. `id` names the part stably across requests
/// (`"master.role"`), so changes to it can be followed; `kind` says what sort
/// of context it is, for breakdowns across agents.
public struct ContextSection: Sendable, Equatable, Codable {
    /// What sort of context a section is. Hosts can name their own kinds.
    public struct Kind: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public init(stringLiteral value: String) { rawValue = value }
        public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }

        /// Role, rules and how to work.
        public static let instructions: Kind = "instructions"
        /// Who the agent is playing.
        public static let persona: Kind = "persona"
        /// What the agent remembers from before this conversation.
        public static let memory: Kind = "memory"
        /// The state of the world the agent works in, as of this request.
        public static let state: Kind = "state"
        /// The skills catalogue.
        public static let skills: Kind = "skills"
        /// Updates delivered into the conversation, rather than said by the person.
        public static let update: Kind = "update"
        /// A summary standing in for compacted history.
        public static let summary: Kind = "summary"
        /// Worked examples.
        public static let example: Kind = "example"
    }

    /// How often a section is expected to change. Sections that rarely change
    /// belong early in a prompt, where providers cache it.
    public enum Stability: String, Sendable, Equatable, Codable {
        /// The same for every request, until the app changes.
        case fixed
        /// Changes between conversations or settings changes.
        case session
        /// Changes from one turn to the next.
        case turn
        /// Changes from one model round to the next.
        case round
    }

    public var id: String
    public var kind: Kind
    public var title: String?
    public var stability: Stability?
    public private(set) var template: PromptTemplate?
    public private(set) var parameters: [ContextParameter]
    /// The rendered text.
    public private(set) var text: String
    /// Where each parameter's value landed in `text`.
    public private(set) var placements: [ParameterPlacement]

    /// A literal section.
    public init(id: String, kind: Kind, title: String? = nil, stability: Stability? = nil, text: String) {
        self.id = id
        self.kind = kind
        self.title = title
        self.stability = stability
        self.template = nil
        self.parameters = []
        self.text = text
        self.placements = []
    }

    /// A section rendered from `template`. Parameters the template doesn't use
    /// are kept, so they stay visible in analytics while unused.
    public init(id: String, kind: Kind, title: String? = nil, stability: Stability? = nil,
                template: PromptTemplate, parameters: [ContextParameter]) {
        self.id = id
        self.kind = kind
        self.title = title
        self.stability = stability
        self.template = template
        self.parameters = parameters
        let rendered = template.render(parameters)
        self.text = rendered.text
        self.placements = rendered.placements
    }

    /// Parameters bound to the section that its template never refers to.
    public var unreferencedParameters: [ContextParameter] {
        let used = Set(placements.map(\.name))
        return parameters.filter { !used.contains($0.name) }
    }
}

/// An agent's context: the prompt as its sections, and the conversation as
/// its entries. Sections are rendered in order into the system message, and
/// empty sections are left out, so a section that has nothing to say this time
/// costs nothing. Entries only ever grow: compaction marks the ones it folds
/// summarized and adds its summary where they were, so the context holds the
/// whole conversation while `history` holds what the model is still sent.
///
/// `id` names the conversation for clients that follow it over many
/// requests. A context that is only a prompt, such as the one an
/// `AgentToolProvider` returns, has none.
public struct AgentContext: Sendable, Equatable, Codable {
    public var id: String?
    public var sections: [ContextSection]
    public var separator: String
    public private(set) var entries: [ContextEntry]

    public init(_ sections: [ContextSection] = [], separator: String = "\n\n") {
        self.init(id: nil, sections: sections, separator: separator, entries: [])
    }

    public init(id: String?, sections: [ContextSection] = [], separator: String = "\n\n", entries: [ContextEntry]) {
        self.id = id
        self.sections = sections
        self.separator = separator
        self.entries = entries
    }

    /// A conversation recorded as plain messages, as hosts kept it before
    /// contexts held entries. System messages are left out, since the
    /// sections stand for the prompt. Each entry's id is derived from its
    /// message, so the same history read again yields the same ids.
    public init(id: String? = nil, history: [ChatMessage]) {
        var occurrences: [String: Int] = [:]
        let entries = history.filter { $0.role != "system" }.map { message in
            let digest = Self.digest(of: message)
            let occurrence = occurrences[digest, default: 0]
            occurrences[digest] = occurrence + 1
            return ContextEntry(id: "m-\(digest)-\(occurrence)", message: message)
        }
        self.init(id: id, entries: entries)
    }

    /// A prompt that is one literal string, as `AgentToolProvider.systemPrompt()` returns.
    public init(literal text: String, id: String = "system", kind: ContextSection.Kind = .instructions) {
        self.init([ContextSection(id: id, kind: kind, text: text)])
    }

    /// Whether the prompt has nothing to say; entries don't count.
    public var isEmpty: Bool { sections.allSatisfy { $0.text.isEmpty } }

    /// The conversation as the model is sent it: the active entries' messages, in order.
    public var history: [ChatMessage] { entries.filter(\.isActive).map(\.message) }

    /// What a request sends: the rendered prompt as a system message, when
    /// there is one, then `history`.
    public func window() -> [ChatMessage] {
        let prompt = render()
        return (prompt.isEmpty ? [] : [ChatMessage(role: "system", content: prompt)]) + history
    }

    public mutating func append(_ section: ContextSection) {
        sections.append(section)
    }

    /// Adds `section` before the first one that changes more often, so a provider's prompt cache keeps serving it when
    /// that one changes.
    mutating func insertByStability(_ section: ContextSection) {
        let order: [ContextSection.Stability] = [.fixed, .session, .turn, .round]
        let own = section.stability.flatMap(order.firstIndex) ?? 0
        let index = sections.firstIndex { other in
            other.stability.flatMap(order.firstIndex).map { $0 > own } ?? false
        }
        sections.insert(section, at: index ?? sections.endIndex)
    }

    public func appending(_ section: ContextSection) -> AgentContext {
        var context = self
        context.append(section)
        return context
    }

    /// Adds `message` to the end of the conversation. `section` describes a
    /// message the host placed there itself, such as an update; `delegation`
    /// holds the helpers behind a `delegate` call's result.
    @discardableResult
    public mutating func append(
        _ message: ChatMessage,
        turnID: String? = nil,
        round: Int? = nil,
        section: ContextSection? = nil,
        delegation: [DelegatedRun]? = nil
    ) -> ContextEntry {
        let entry = ContextEntry(
            message: message,
            turnID: turnID,
            round: round,
            section: section,
            delegation: delegation
        )
        entries.append(entry)
        return entry
    }

    /// Store the round's feedback once, outside the tool's original message.
    mutating func recordMeter(_ text: @autoclosure () -> String) {
        guard let last = entries.indices.last, entries[last].isActive,
              entries[last].kind == .toolResult, entries[last].contextMeter == nil else { return }
        entries[last].contextMeter = text()
    }

    /// What a tool call the conversation never answered is answered with by `answerPendingToolCalls()`.
    public static let unansweredToolResult = "ERROR: The turn ended before this tool ran."

    /// Answers each tool call of the latest assistant message that has no result yet, as a turn stopped mid-round
    /// leaves them, so the conversation can go on: providers require every call to be answered before the next
    /// message. Calls followed by anything but their results are left alone.
    public mutating func answerPendingToolCalls(with content: String = Self.unansweredToolResult) {
        let active = entries.filter(\.isActive)
        guard let index = active.lastIndex(where: { $0.message.role == "assistant" && !($0.message.tool_calls ?? []).isEmpty }),
              active[(index + 1)...].allSatisfy({ $0.message.role == "tool" }) else { return }
        let caller = active[index]
        let answered = Set(active[(index + 1)...].compactMap(\.message.tool_call_id))
        for call in caller.message.tool_calls ?? [] where !answered.contains(call.id) {
            append(ChatMessage(role: "tool", content: content, tool_call_id: call.id, name: call.function.name),
                   turnID: caller.turnID, round: caller.round)
        }
    }

    /// Archive by position so identical turns retain the most recent entry IDs.
    mutating func retainActiveSuffix(count: Int) {
        let active = entries.indices.filter { entries[$0].isActive }
        for index in active.dropLast(count) {
            entries[index].state = .summarized(by: nil)
        }
    }

    /// Takes on `canonical`, a compactor's rewrite of `history`, without
    /// losing anything: messages it kept at either end keep their entries,
    /// the entries in between are marked summarized, and the messages it put
    /// in their place become new entries where they were. Any compactor
    /// works, since only its output is compared.
    public mutating func applyCompaction(_ canonical: [ChatMessage], turnID: String? = nil, round: Int? = nil) {
        let active = entries.indices.filter { entries[$0].isActive }
        let current = active.map { entries[$0].message }
        guard current != canonical else { return }

        let shorter = min(current.count, canonical.count)
        var prefix = 0
        while prefix < shorter, current[prefix] == canonical[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < shorter - prefix, current[current.count - 1 - suffix] == canonical[canonical.count - 1 - suffix] {
            suffix += 1
        }

        let folded = active[prefix..<(current.count - suffix)]
        let added = canonical[prefix..<(canonical.count - suffix)].map {
            ContextEntry(message: $0, turnID: turnID, round: round)
        }
        let summaryID = (added.first { $0.kind == .summary } ?? added.first)?.id
        for index in folded {
            entries[index].state = .summarized(by: summaryID)
        }
        let insertion = folded.last.map { $0 + 1 } ?? (prefix < active.count ? active[prefix] : entries.count)
        entries.insert(contentsOf: added, at: insertion)
    }

    public func render() -> String {
        sections.filter { !$0.text.isEmpty }.map(\.text).joined(separator: separator)
    }

    /// One message a request sent: the entry it stands for, and the message
    /// itself, which is the entry's own unless the request sent it rewritten.
    public struct ProjectedMessage: Sendable, Equatable {
        public var entry: ContextEntry
        public var message: ChatMessage
        public var isMasked: Bool

        public init(entry: ContextEntry, message: ChatMessage, isMasked: Bool) {
            self.entry = entry
            self.message = message
            self.isMasked = isMasked
        }
    }

    /// The conversation as `window` sent it, in order; with no window, the
    /// active entries as they are. Nil when the window doesn't fit this
    /// context: a slot names an entry it doesn't have or one that isn't active,
    /// names an entry twice, or puts in an entry's place a message of another
    /// role or one that makes or answers different tool calls.
    public func projected(_ window: ContextWindow?) -> [ProjectedMessage]? {
        guard let window else {
            return entries.filter(\.isActive).map { ProjectedMessage(entry: $0, message: $0.message, isMasked: false) }
        }
        var byID: [String: ContextEntry] = [:]
        for entry in entries where byID[entry.id] == nil { byID[entry.id] = entry }
        var seen: Set<String> = []
        var projected: [ProjectedMessage] = []
        for slot in window.slots {
            guard let entry = byID[slot.entryID], entry.isActive, seen.insert(entry.id).inserted else { return nil }
            let message = slot.projection ?? entry.message
            guard Self.isSameShape(message, entry.message) else { return nil }
            projected.append(ProjectedMessage(entry: entry, message: message, isMasked: slot.isMasked))
        }
        return projected
    }

    /// The messages of a request that sent `window`: the rendered prompt as a
    /// system message, when there is one, then `projected(window)`. Nil when
    /// the window doesn't fit this context.
    public func messages(in window: ContextWindow?) -> [ChatMessage]? {
        guard let projected = projected(window) else { return nil }
        let prompt = render()
        return (prompt.isEmpty ? [] : [ChatMessage(role: "system", content: prompt)]) + projected.map(\.message)
    }

    /// The active entry each of `projection`'s messages stands for, in order.
    /// A message is the next entry as it is, or a later one as it is when the
    /// projection left entries out, or the next entry rewritten without
    /// changing what it is (see `isSameShape`). Nil when a message can't be
    /// placed.
    func align(_ projection: [ChatMessage]) -> [ContextEntry]? {
        let active = entries.filter(\.isActive)
        var next = 0
        var aligned: [ContextEntry] = []
        for message in projection {
            if next < active.count, active[next].message == message {
                aligned.append(active[next])
                next += 1
            } else if let later = active[min(next, active.count)...].firstIndex(where: { $0.message == message }) {
                aligned.append(active[later])
                next = later + 1
            } else if next < active.count, Self.isSameShape(message, active[next].message) {
                aligned.append(active[next])
                next += 1
            } else {
                return nil
            }
        }
        return aligned
    }

    /// Whether `message` can stand in for `original`: the same role, answering
    /// the same tool call and making the same ones.
    static func isSameShape(_ message: ChatMessage, _ original: ChatMessage) -> Bool {
        message.role == original.role && message.tool_call_id == original.tool_call_id
            && message.tool_calls == original.tool_calls
    }

    /// The rendered text, and where each section landed in it when it is the
    /// content of message `message` of a request.
    public func rendered(message: Int) -> (text: String, segments: [ContextSegment]) {
        var segments: [ContextSegment] = []
        var parts: [String] = []
        var bytes = 0
        let separatorBytes = separator.utf8.count
        for section in sections where !section.text.isEmpty {
            if !parts.isEmpty { bytes += separatorBytes }
            segments.append(ContextSegment(message: message, start: bytes, section: section))
            parts.append(section.text)
            bytes += section.text.utf8.count
        }
        return (parts.joined(separator: separator), segments)
    }

    /// A 64-bit FNV-1a digest of what makes a message itself, in hex: stable
    /// across launches, unlike `Hasher`.
    static func digest(of message: ChatMessage) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        let calls = (message.tool_calls ?? []).map { "\($0.id)\u{1F}\($0.function.name)\u{1F}\($0.function.arguments)" }
        let attachments = message.attachments.map(Self.digestField)
        let fields = [message.role, message.content ?? "", message.tool_call_id ?? "", message.name ?? ""] + calls
            + attachments
        for byte in fields.joined(separator: "\u{1E}").utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    /// What identifies an attachment in a digest: its media type and where its
    /// bytes are, with bytes reduced to their own FNV-1a digest.
    private static func digestField(_ attachment: ChatAttachment) -> String {
        let source: String
        switch attachment.source {
        case .url(let url): source = "url:" + url.absoluteString
        case .reference(let id): source = "ref:" + id
        case .data(let data):
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in data {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
            source = "data:" + String(hash, radix: 16)
        }
        return "\u{1D}" + [attachment.mimeType ?? "", attachment.name ?? "", source].joined(separator: "\u{1F}")
    }
}

// MARK: - Codable

extension AgentContext {
    private enum CodingKeys: String, CodingKey {
        case id, sections, separator, entries
    }

    /// Contexts encoded before they held a conversation decode with no id and no entries.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decodeIfPresent(String.self, forKey: .id),
            sections: try container.decode([ContextSection].self, forKey: .sections),
            separator: try container.decode(String.self, forKey: .separator),
            entries: try container.decodeIfPresent([ContextEntry].self, forKey: .entries) ?? []
        )
    }
}
/// starting `start` UTF-8 bytes in and running for the section's text.
public struct ContextSegment: Sendable, Equatable, Codable {
    public var message: Int
    public var start: Int
    public var section: ContextSection

    public init(message: Int, start: Int, section: ContextSection) {
        self.message = message
        self.start = start
        self.section = section
    }

    public var length: Int { section.text.utf8.count }
}

/// The described parts of one request's messages. Content no segment covers,
/// such as the conversation itself, is left for clients to measure by role.
public struct ContextManifest: Sendable, Equatable, Codable {
    public var segments: [ContextSegment]

    public init(segments: [ContextSegment] = []) {
        self.segments = segments
    }

    /// Records a section a host placed in message `message` itself, such as an
    /// update it appended to the conversation.
    public mutating func add(_ section: ContextSection, message: Int, start: Int = 0) {
        segments.append(ContextSegment(message: message, start: start, section: section))
    }

    /// The segments that still match `messages`: a host that rebuilt the
    /// messages may have moved or rewritten what a segment describes, and a
    /// segment that no longer lines up is dropped rather than misreported.
    public func validated(against messages: [ChatMessage]) -> ContextManifest {
        ContextManifest(segments: segments.filter { segment in
            guard messages.indices.contains(segment.message), let content = messages[segment.message].content,
                  segment.start >= 0, segment.start + segment.length <= content.utf8.count else { return false }
            let utf8 = content.utf8
            let from = utf8.index(utf8.startIndex, offsetBy: segment.start)
            let to = utf8.index(from, offsetBy: segment.length)
            return utf8[from..<to].elementsEqual(segment.section.text.utf8)
        })
    }
}
