//
//  DelegatedTask.swift
//  SwiftAgent
//
//  A task as the model hands it to a helper, read from a `delegate` call.
//

import Foundation

/// One task an agent gave a helper.
public struct DelegatedTask: Sendable, Equatable {
    /// A few words that name the task.
    public var title: String
    /// The helper's whole brief, sent as its first message.
    public var instructions: String
    /// Whether the helper may use tools that change things.
    public var canEdit: Bool

    public init(title: String, instructions: String, canEdit: Bool = false) {
        self.title = title
        self.instructions = instructions
        self.canEdit = canEdit
    }

    // MARK: - Parsing

    /// What is wrong with a call's arguments, worded for the model to correct.
    struct InvalidArguments: Error, CustomStringConvertible {
        let description: String
    }

    static func tasks(in arguments: JSONValue, limit: Int) throws -> [DelegatedTask] {
        guard let items = arguments["tasks"]?.arrayValue, (1...limit).contains(items.count) else {
            throw InvalidArguments(description: "Pass 1 to \(limit) `tasks`; delegate again for more.")
        }
        return try items.enumerated().map { index, item in
            guard let title = text("title", in: item), let instructions = text("instructions", in: item) else {
                throw InvalidArguments(description: "Task \(index + 1) needs a `title` and `instructions`.")
            }
            return DelegatedTask(title: title, instructions: instructions, canEdit: item["can_edit"] == .bool(true))
        }
    }

    private static func text(_ key: String, in item: JSONValue) -> String? {
        let text = item[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }
}
