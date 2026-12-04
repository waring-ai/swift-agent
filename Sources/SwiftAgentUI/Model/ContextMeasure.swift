//
//  ContextMeasure.swift
//  SwiftAgentUI
//
//  How the inspector sizes what fills a context. Providers count tokens with
//  their own tokenizers, so the default is an estimate from UTF-8 bytes; hosts
//  that know their model's ratio pass their own, or switch to exact bytes or
//  characters.
//

import SwiftAgent
import SwiftUI

/// The unit the inspector sizes context in.
public enum ContextMeasure: Sendable, Hashable {
    /// Tokens estimated as UTF-8 bytes divided by `bytesPerToken`, rounded up.
    case estimatedTokens(bytesPerToken: Double)
    /// UTF-8 bytes, which is what manifests and placements are measured in.
    case utf8Bytes
    /// User-perceived characters.
    case characters

    /// Tokens at four bytes each, a fair estimate for English prose and code.
    public static let tokens = ContextMeasure.estimatedTokens(bytesPerToken: 4)

    /// The size of `text` in this unit.
    public func size(of text: String) -> Int {
        switch self {
        case .estimatedTokens(let bytesPerToken):
            guard bytesPerToken > 0, !text.isEmpty else { return 0 }
            return Int((Double(text.utf8.count) / bytesPerToken).rounded(.up))
        case .utf8Bytes:
            return text.utf8.count
        case .characters:
            return text.count
        }
    }

    /// The size of what `message` says: its text, and the names and arguments of any tool calls it makes.
    /// Attachments aren't counted, since what they cost depends on the provider.
    public func size(of message: ChatMessage) -> Int {
        let calls = (message.tool_calls ?? []).map { size(of: $0.function.name) + size(of: $0.function.arguments) }
        return size(of: message.content ?? "") + calls.reduce(0, +)
    }

    /// The size of a tool definition as a request sends it: its name, description and parameter schema.
    public func size(of tool: ChatTool) -> Int {
        size(of: tool.function.name) + size(of: tool.function.description)
            + size(of: tool.function.parameters.displayText)
    }

    /// A short label for the unit, such as "tokens".
    public var unitName: String {
        switch self {
        case .estimatedTokens: return "tokens"
        case .utf8Bytes: return "bytes"
        case .characters: return "chars"
        }
    }

    /// Whether sizes in this unit are an estimate.
    public var isEstimate: Bool {
        if case .estimatedTokens = self { return true }
        return false
    }

    /// `value` with its unit, compacted past a thousand: "812 tokens", "~12.4k tokens", "3.1 MB".
    public func format(_ value: Int) -> String {
        let prefix = isEstimate ? "~" : ""
        switch self {
        case .utf8Bytes:
            return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
        case .estimatedTokens, .characters:
            return prefix + Self.compact(value) + " " + unitName
        }
    }

    /// `value` alone, compacted past a thousand: "812", "12.4k", "1.2M".
    public static func compact(_ value: Int) -> String {
        let magnitude = abs(Double(value))
        switch magnitude {
        case ..<1_000:
            return String(value)
        case ..<1_000_000:
            return String(format: "%.1fk", Double(value) / 1_000).replacingOccurrences(of: ".0k", with: "k")
        default:
            return String(format: "%.1fM", Double(value) / 1_000_000).replacingOccurrences(of: ".0M", with: "M")
        }
    }
}

// MARK: - Environment

private struct ContextMeasureKey: EnvironmentKey {
    static let defaultValue = ContextMeasure.tokens
}

public extension EnvironmentValues {
    /// The unit inspector views size context in. Defaults to `ContextMeasure.tokens`.
    var contextMeasure: ContextMeasure {
        get { self[ContextMeasureKey.self] }
        set { self[ContextMeasureKey.self] = newValue }
    }
}

public extension View {
    /// Sets the unit inspector views inside this one size context in.
    func contextMeasure(_ measure: ContextMeasure) -> some View {
        environment(\.contextMeasure, measure)
    }
}
