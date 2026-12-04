//
//  ContextBreakdown.swift
//  SwiftAgentUI
//
//  What fills a context, measured: the prompt by section and kind, and the
//  conversation by kind, split into what the model is still sent and what
//  compaction folded away. Built from a context alone, or from a request,
//  where the request's metadata says which section and entry each part is.
//

import Foundation
import SwiftAgent

/// The parts of a context or request with their sizes, in one `ContextMeasure`.
public struct ContextBreakdown: Sendable, Equatable {
    /// One part: every section or entry of one category.
    public struct Slice: Sendable, Equatable, Identifiable {
        public var category: ContextCategory
        public var size: Int
        /// How many sections, entries, messages or tools the slice holds.
        public var count: Int

        public var id: ContextCategory { category }

        public init(category: ContextCategory, size: Int, count: Int) {
            self.category = category
            self.size = size
            self.count = count
        }
    }

    /// One prompt section and its size.
    public struct SectionSize: Sendable, Equatable, Identifiable {
        public var section: ContextSection
        public var size: Int

        public var id: String { section.id }
    }

    /// The sent parts, prompt first, each category once, in order of first appearance.
    public private(set) var slices: [Slice]
    /// Each non-empty prompt section, in prompt order.
    public private(set) var sections: [SectionSize]
    /// The size of the entries compaction folded away: kept in the context, no longer sent.
    public private(set) var summarizedSize = 0
    /// How many entries compaction folded away.
    public private(set) var summarizedCount = 0
    public let measure: ContextMeasure

    /// Everything sent: the sum of `slices`.
    public var total: Int { slices.reduce(0) { $0 + $1.size } }

    /// The part of `total` that is prompt.
    public var promptSize: Int { slices.filter(\.category.isPrompt).reduce(0) { $0 + $1.size } }

    /// The part of `total` that is conversation.
    public var conversationSize: Int {
        slices.filter { if case .conversation = $0.category { return true } else { return false } }
            .reduce(0) { $0 + $1.size }
    }

    /// The size of `category`'s slice, or zero.
    public func size(of category: ContextCategory) -> Int {
        slices.first { $0.category == category }?.size ?? 0
    }

    /// A context as its next request would send it: the rendered prompt, and the active entries as they are.
    public init(context: AgentContext, measure: ContextMeasure = .tokens) {
        self.measure = measure
        self.slices = []
        self.sections = []
        for section in context.sections where !section.text.isEmpty {
            let size = measure.size(of: section.text)
            sections.append(SectionSize(section: section, size: size))
            add(.prompt(section.kind), size: size)
        }
        for entry in context.entries {
            let size = measure.size(of: entry.message)
            if entry.isActive {
                add(.conversation(entry.kind), size: size)
            } else {
                summarizedSize += size
                summarizedCount += 1
            }
        }
    }

    /// What `request` sent. With metadata, the system message is split by the sections its manifest names
    /// and each message is sized by the entry its window says it is, as sent rather than as the entry holds
    /// it; without, the system message counts as undescribed and messages by role.
    public init(request: ChatCompletionRequest, measure: ContextMeasure = .tokens) {
        self.measure = measure
        self.slices = []
        self.sections = []
        let metadata = request.metadata
        let manifest = metadata?.context?.validated(against: request.messages) ?? ContextManifest()
        let entries = Self.entriesByMessage(metadata)

        for (index, message) in request.messages.enumerated() {
            guard message.role == "system" else {
                let kind = entries[index]?.kind ?? ContextEntry.Kind(role: message.role)
                add(.conversation(kind), size: measure.size(of: message))
                continue
            }
            let segments = manifest.segments.filter { $0.message == index }
            for segment in segments {
                let size = measure.size(of: segment.section.text)
                if index == 0 {
                    sections.append(SectionSize(section: segment.section, size: size))
                }
                add(.prompt(segment.section.kind), size: size)
            }
            let rest = Self.uncovered(message.content ?? "", by: segments)
            if segments.isEmpty || !rest.isEmpty {
                add(.undescribed, size: measure.size(of: rest), counting: segments.isEmpty)
            }
        }
        for tool in request.tools ?? [] {
            add(.tools, size: measure.size(of: tool))
        }
    }

    // MARK: - Helpers

    private mutating func add(_ category: ContextCategory, size: Int, counting: Bool = true) {
        if let index = slices.firstIndex(where: { $0.category == category }) {
            slices[index].size += size
            slices[index].count += counting ? 1 : 0
        } else {
            slices.append(Slice(category: category, size: size, count: counting ? 1 : 0))
        }
    }

    /// The text of `content` no segment covers, less separators: whitespace alone is nothing worth sizing.
    static func uncovered(_ content: String, by segments: [ContextSegment]) -> String {
        let bytes = Array(content.utf8)
        var covered = [Bool](repeating: false, count: bytes.count)
        for segment in segments {
            let lower = max(0, segment.start)
            let upper = min(bytes.count, segment.start + segment.length)
            guard lower < upper else { continue }
            for index in lower..<upper {
                covered[index] = true
            }
        }
        let rest = zip(bytes, covered).filter { !$0.1 }.map(\.0)
        let text = String(decoding: rest, as: UTF8.self)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The entry each of a request's messages is, by message index, as its window says.
    private static func entriesByMessage(_ metadata: AgentRequestMetadata?) -> [Int: ContextEntry] {
        guard let conversation = metadata?.conversation, let window = metadata?.window else { return [:] }
        let byID = Dictionary(conversation.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [Int: ContextEntry] = [:]
        for slot in window.slots {
            result[slot.message] = byID[slot.entryID]
        }
        return result
    }
}

extension ContextEntry.Kind {
    /// The kind a message of `role` is, for messages no entry describes.
    init(role: String) {
        switch role {
        case "user": self = .user
        case "assistant": self = .assistant
        case "tool": self = .toolResult
        default: self = .other
        }
    }
}
