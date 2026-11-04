//
//  AgentContext.swift
//  SwiftAgent
//
//  An agent's prompt as the parts it is made of: named sections, each either
//  literal text or a template with parameters. The loop renders the sections
//  into the system message as before, and describes where each one landed in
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

/// An agent's prompt as its sections, rendered in order. Empty sections are
/// left out, so a section that has nothing to say this time costs nothing.
public struct AgentContext: Sendable, Equatable, Codable {
    public var sections: [ContextSection]
    public var separator: String

    public init(_ sections: [ContextSection] = [], separator: String = "\n\n") {
        self.sections = sections
        self.separator = separator
    }

    /// A prompt that is one literal string, as `AgentToolProvider.systemPrompt()` returns.
    public init(literal text: String, id: String = "system", kind: ContextSection.Kind = .instructions) {
        self.init([ContextSection(id: id, kind: kind, text: text)])
    }

    public var isEmpty: Bool { sections.allSatisfy { $0.text.isEmpty } }

    public mutating func append(_ section: ContextSection) {
        sections.append(section)
    }

    public func appending(_ section: ContextSection) -> AgentContext {
        var context = self
        context.append(section)
        return context
    }

    public func render() -> String {
        sections.filter { !$0.text.isEmpty }.map(\.text).joined(separator: separator)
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
}

/// Where a section sits in a request: the content of message `message`,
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
