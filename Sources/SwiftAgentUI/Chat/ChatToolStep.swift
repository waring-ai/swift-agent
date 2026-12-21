//
//  ChatToolStep.swift
//  SwiftAgentUI
//
//  A tool call as a chat shows it to the person: what the agent did, about
//  what, and whether it worked, rather than the call's wire form.
//

import SwiftAgent

/// One tool call the agent made, and its outcome once it finished.
public struct ChatToolStep: Sendable, Equatable, Identifiable {
    // MARK: - Nested types

    /// Where a call is.
    public enum State: Sendable, Equatable {
        case running
        case succeeded
        /// The tool answered with an error (a result starting `ERROR`), which the agent reads and works around.
        case failed
    }

    // MARK: - Properties

    public var id: String
    /// The tool's qualified name, such as `files__read`.
    public var name: String
    public var arguments: JSONValue
    public var state: State
    /// What the tool returned; nil while it runs.
    public var result: String?
    /// The images and files the tool returned with `result`.
    public var attachments: [ChatAttachment]
    /// How long the call took, formatted, when known.
    public var duration: String?

    // MARK: - Init

    public init(
        id: String,
        name: String,
        arguments: JSONValue = .object([:]),
        state: State = .running,
        result: String? = nil,
        attachments: [ChatAttachment] = [],
        duration: String? = nil
    ) {
        self.id = id
        self.name = name
        self.arguments = arguments
        self.state = state
        self.result = result
        self.attachments = attachments
        self.duration = duration
    }

    /// The step for `call`, finished with `result` and its `attachments` when there is one.
    public init(call: ToolCall, result: String?, attachments: [ChatAttachment] = []) {
        let arguments = JSONValue.parse(call.function.arguments) ?? .string(call.function.arguments)
        self.init(
            id: call.id,
            name: call.function.name,
            arguments: arguments,
            state: result.map(Self.state(of:)) ?? .running,
            result: result,
            attachments: attachments
        )
    }

    // MARK: - Reading

    /// The tool's name without its source, such as `read` for `files__read`.
    public var shortName: String { AgentLoop.shortToolName(name) }

    /// Where the tool comes from, such as `files` for `files__read`; nil for an unqualified name.
    public var source: String? {
        guard let range = name.range(of: "__") else { return nil }
        return String(name[..<range.lowerBound])
    }

    /// The tool's name as words, such as "Search context history" for `search_context_history`.
    public var title: String {
        let words = shortName.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            .split(separator: " ")
            .map { Self.spelledWords[String($0)] ?? String($0) }
            .joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// The script the call runs, such as a Code Mode `run_ocaml` call's: its `code` argument, when it has one.
    public var script: String? {
        guard let code = arguments.objectValue?["code"]?.stringValue,
              !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        return code
    }

    /// The argument that says what the call is about, such as a path or a query: the first of the usual names, or
    /// the only string argument. For a script, its first line that does something.
    public var subject: String? {
        if let script {
            return Self.firstStatement(of: script)
        }
        guard let fields = arguments.objectValue else { return nil }
        for key in Self.subjectKeys {
            if let value = fields[key]?.stringValue, !value.isEmpty {
                return value
            }
        }
        let strings = fields.values.compactMap(\.stringValue).filter { !$0.isEmpty }
        return strings.count == 1 ? strings[0] : nil
    }

    // MARK: - Helpers

    private static let subjectKeys = ["path", "file", "query", "url", "command", "name", "id", "filter"]

    /// Words a tool name holds in lower case that read wrong that way.
    private static let spelledWords = ["ocaml": "OCaml"]

    /// The first line of `script` that isn't blank, a comment or an `open`, trimmed.
    private static func firstStatement(of script: String) -> String? {
        let lines = script.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let statement = lines.first { line in
            !line.isEmpty && !line.hasPrefix("(*") && !line.hasPrefix("//") && !line.hasPrefix("#")
                && !line.hasPrefix("open ")
        }
        return statement ?? lines.first { !$0.isEmpty }
    }

    /// Whether `result` is the error the agent loop reports for a failed call.
    static func state(of result: String) -> State {
        result.hasPrefix("ERROR") ? .failed : .succeeded
    }
}
