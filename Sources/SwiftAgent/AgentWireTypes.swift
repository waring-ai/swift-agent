//
//  AgentWireTypes.swift
//  SwiftAgent
//
//  Core JSON, wire types, pricing, and spend models shared across agent nodes
//  and the Workbench Agent Companion.
//

import Foundation

// MARK: - JSONValue

public enum JSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    // MARK: Codable

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let v = try? c.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? c.decode(Int.self) {
            self = .int(v)
        } else if let v = try? c.decode(Double.self) {
            self = .double(v)
        } else if let v = try? c.decode(String.self) {
            self = .string(v)
        } else if let v = try? c.decode([JSONValue].self) {
            self = .array(v)
        } else if let v = try? c.decode([String: JSONValue].self) {
            self = .object(v)
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    // MARK: Convenience

    public var objectValue: [String: JSONValue]? { if case let .object(o) = self { return o } else { return nil } }
    public var arrayValue: [JSONValue]? { if case let .array(a) = self { return a } else { return nil } }
    public var stringValue: String? { if case let .string(s) = self { return s } else { return nil } }
    public var boolValue: Bool? { if case let .bool(b) = self { return b } else { return nil } }

    /// Numeric reading that accepts either JSON number form.
    public var doubleValue: Double? {
        switch self {
        case .int(let v): return Double(v)
        case .double(let v): return v
        default: return nil
        }
    }

    public subscript(_ key: String) -> JSONValue? { objectValue?[key] }

    /// Parses a JSON string (e.g. an LLM tool-call `arguments` payload) into a value.
    public static func parse(_ string: String) -> JSONValue? {
        guard let data = string.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// A compact, human-readable rendering — used when flattening tool results
    /// or arguments into text.
    public var displayText: String {
        switch self {
        case .null: return ""
        case .bool(let v): return String(v)
        case .int(let v): return String(v)
        case .double(let v): return String(v)
        case .string(let v): return v
        case .array, .object:
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            if let data = try? enc.encode(self), let s = String(data: data, encoding: .utf8) { return s }
            return ""
        }
    }

    // MARK: Ordered rendering

    public func prettyText(keyOrder: [String] = []) -> String {
        var out = ""
        JSONValue.write(self, order: keyOrder, depth: 0, into: &out)
        return out
    }

    private static func write(_ value: JSONValue, order: [String], depth: Int, into out: inout String) {
        let pad = String(repeating: "  ", count: depth)
        let inner = String(repeating: "  ", count: depth + 1)
        switch value {
        case .null: out += "null"
        case .bool(let v): out += v ? "true" : "false"
        case .int(let v): out += String(v)
        case .double(let v): out += number(v)
        case .string(let v): out += quote(v)
        case .array(let items):
            guard !items.isEmpty else { out += "[]"; return }
            out += "[\n"
            for (i, item) in items.enumerated() {
                out += inner
                write(item, order: order, depth: depth + 1, into: &out)
                out += i == items.count - 1 ? "\n" : ",\n"
            }
            out += pad + "]"
        case .object(let fields):
            guard !fields.isEmpty else { out += "{}"; return }
            let keys = ordering(fields.keys, first: order)
            out += "{\n"
            for (i, key) in keys.enumerated() {
                out += inner + quote(key) + ": "
                write(fields[key] ?? .null, order: [], depth: depth + 1, into: &out)
                out += i == keys.count - 1 ? "\n" : ",\n"
            }
            out += pad + "}"
        }
    }

    private static func ordering(_ keys: Dictionary<String, JSONValue>.Keys, first: [String]) -> [String] {
        let present = Set(keys)
        var result = first.filter { present.contains($0) }
        let taken = Set(result)
        result.append(contentsOf: keys.filter { !taken.contains($0) }.sorted())
        return result
    }

    private static func number(_ value: Double) -> String {
        guard value.isFinite else { return "null" }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        return String(value)
    }

    private static func quote(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}

// MARK: - LLM Wire Types

public struct FunctionCall: Codable, Sendable, Equatable {
    public var name: String
    public var arguments: String   // JSON-encoded string

    public init(name: String, arguments: String) {
        self.name = name
        self.arguments = arguments
    }
}

public struct ToolCall: Codable, Sendable, Equatable {
    public var id: String
    public var type: String
    public var function: FunctionCall

    public init(id: String, type: String = "function", function: FunctionCall) {
        self.id = id
        self.type = type
        self.function = function
    }
}

/// One message of a conversation, in OpenAI's chat shape. Its content is
/// `parts`: text, and any images or files (see `ChatContentPart`). `content`
/// reads and writes the text, so text-only code never deals with parts.
public struct ChatMessage: Sendable, Equatable {
    public var role: String
    /// Nil when the message has no content at all, as an assistant message
    /// with only tool calls may.
    public var parts: [ChatContentPart]?
    public var tool_calls: [ToolCall]?
    public var tool_call_id: String?
    public var name: String?

    public init(role: String, content: String? = nil, tool_calls: [ToolCall]? = nil,
                tool_call_id: String? = nil, name: String? = nil) {
        self.init(role: role, parts: content.map { [.text($0)] }, tool_calls: tool_calls,
                  tool_call_id: tool_call_id, name: name)
    }

    public init(role: String, parts: [ChatContentPart]?, tool_calls: [ToolCall]? = nil,
                tool_call_id: String? = nil, name: String? = nil) {
        self.role = role
        self.parts = parts
        self.tool_calls = tool_calls
        self.tool_call_id = tool_call_id
        self.name = name
    }

    /// The message's text: its text parts, joined with newlines. Setting it
    /// replaces the text and keeps any attachments, after it.
    public var content: String? {
        get {
            guard let parts else { return nil }
            return parts.compactMap(\.text).joined(separator: "\n")
        }
        set {
            let attachments = (parts ?? []).filter { $0.text == nil }
            let text = newValue.map { [ChatContentPart.text($0)] } ?? []
            parts = text.isEmpty && attachments.isEmpty ? nil : text + attachments
        }
    }

    /// The message's images and files, in order.
    public var attachments: [ChatAttachment] { (parts ?? []).compactMap(\.attachment) }

    /// The message with every host reference replaced by what `resolve`
    /// returns, for sending it somewhere that can't read references.
    public func resolvingReferences(
        _ resolve: (ChatAttachment) async throws -> ChatAttachment
    ) async rethrows -> ChatMessage {
        guard let parts, parts.contains(where: { $0.attachment.map(Self.isReference) ?? false }) else { return self }
        var resolved: [ChatContentPart] = []
        for part in parts {
            switch part {
            case .image(let attachment) where Self.isReference(attachment):
                resolved.append(.image(try await resolve(attachment)))
            case .file(let attachment) where Self.isReference(attachment):
                resolved.append(.file(try await resolve(attachment)))
            default:
                resolved.append(part)
            }
        }
        var message = self
        message.parts = resolved
        return message
    }

    private static func isReference(_ attachment: ChatAttachment) -> Bool {
        if case .reference = attachment.source { return true }
        return false
    }
}

// MARK: - ChatMessage Codable

/// `content` is a string when the message is a single text part, and an array
/// of content parts otherwise, as OpenAI's wire has it.
extension ChatMessage: Codable {
    private enum CodingKeys: String, CodingKey {
        case role, content, tool_calls, tool_call_id, name
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let parts: [ChatContentPart]?
        if try !container.contains(.content) || container.decodeNil(forKey: .content) {
            parts = nil
        } else if let text = try? container.decode(String.self, forKey: .content) {
            parts = [.text(text)]
        } else {
            parts = try container.decode([ChatContentPart].self, forKey: .content)
        }
        self.init(
            role: try container.decode(String.self, forKey: .role),
            parts: parts,
            tool_calls: try container.decodeIfPresent([ToolCall].self, forKey: .tool_calls),
            tool_call_id: try container.decodeIfPresent(String.self, forKey: .tool_call_id),
            name: try container.decodeIfPresent(String.self, forKey: .name)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        if let parts {
            if parts.count == 1, let text = parts[0].text {
                try container.encode(text, forKey: .content)
            } else {
                try container.encode(parts, forKey: .content)
            }
        }
        try container.encodeIfPresent(tool_calls, forKey: .tool_calls)
        try container.encodeIfPresent(tool_call_id, forKey: .tool_call_id)
        try container.encodeIfPresent(name, forKey: .name)
    }
}

public struct FunctionDef: Codable, Sendable, Equatable {
    public var name: String
    public var description: String
    public var parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

public struct ChatTool: Codable, Sendable, Equatable {
    public var type = "function"
    public var function: FunctionDef

    public init(type: String = "function", function: FunctionDef) {
        self.type = type
        self.function = function
    }
}

public struct UsageRequest: Codable, Sendable, Equatable {
    public var include: Bool = true

    public init(include: Bool = true) {
        self.include = include
    }
}

public struct ChatCompletionRequest: Codable, Sendable {
    public var model: String
    public var messages: [ChatMessage]
    public var tools: [ChatTool]?
    public var tool_choice: JSONValue?
    public var temperature: Double?
    public var usage: UsageRequest?
    /// Which agent is asking and why. Never encoded: it is for clients that
    /// carry attribution on their own channel, not for the HTTP wire.
    public var metadata: AgentRequestMetadata?

    private enum CodingKeys: String, CodingKey {
        case model, messages, tools, tool_choice, temperature, usage
    }

    public init(model: String, messages: [ChatMessage], tools: [ChatTool]? = nil,
                tool_choice: JSONValue? = nil, temperature: Double? = nil, usage: UsageRequest? = nil,
                metadata: AgentRequestMetadata? = nil) {
        self.model = model
        self.messages = messages
        self.tools = tools
        self.tool_choice = tool_choice
        self.temperature = temperature
        self.usage = usage
        self.metadata = metadata
    }
}

public struct Usage: Codable, Sendable, Equatable {
    /// How the prompt's tokens break down, in the shape OpenAI-compatible endpoints report it.
    public struct PromptTokensDetails: Codable, Sendable, Equatable {
        /// Prompt tokens the provider served from its prompt cache. They are part of `prompt_tokens`.
        public var cached_tokens: Int?

        public init(cached_tokens: Int? = nil) {
            self.cached_tokens = cached_tokens
        }
    }

    public var prompt_tokens: Int?
    public var completion_tokens: Int?
    public var total_tokens: Int?
    public var cost: Double?
    public var prompt_tokens_details: PromptTokensDetails?

    /// Prompt tokens the provider served from its prompt cache, when it says.
    public var cachedPromptTokens: Int? { prompt_tokens_details?.cached_tokens }

    public init(prompt_tokens: Int? = nil, completion_tokens: Int? = nil, total_tokens: Int? = nil, cost: Double? = nil,
                cachedPromptTokens: Int? = nil) {
        self.prompt_tokens = prompt_tokens
        self.completion_tokens = completion_tokens
        self.total_tokens = total_tokens
        self.cost = cost
        self.prompt_tokens_details = cachedPromptTokens.map { PromptTokensDetails(cached_tokens: $0) }
    }
}

public struct Choice: Codable, Sendable, Equatable {
    public var message: ChatMessage
    public var finish_reason: String?

    public init(message: ChatMessage, finish_reason: String? = nil) {
        self.message = message
        self.finish_reason = finish_reason
    }

    /// Whether the output limit stopped the model before it was done, as OpenAI or Anthropic puts it.
    var isCutOff: Bool { finish_reason == "length" || finish_reason == "max_tokens" }

    /// Whether the provider withheld the reply, so asking again would get the same answer.
    var isFiltered: Bool { finish_reason == "content_filter" || finish_reason == "refusal" }
}

public struct ChatCompletionResponse: Codable, Sendable, Equatable {
    public var choices: [Choice]
    public var usage: Usage?

    public init(choices: [Choice], usage: Usage? = nil) {
        self.choices = choices
        self.usage = usage
    }
}

// MARK: - Provider & Connection Snapshot

public struct ModelPrice: Codable, Sendable, Equatable {
    public var inputPer1M: Double = 0
    public var outputPer1M: Double = 0

    public var isSet: Bool { inputPer1M > 0 || outputPer1M > 0 }

    public init(inputPer1M: Double = 0, outputPer1M: Double = 0) {
        self.inputPer1M = inputPer1M
        self.outputPer1M = outputPer1M
    }
}

public enum LLMProvider: String, Codable, Sendable, CaseIterable, Equatable {
    case agentPortal
    case openAICompatible
}

public struct LLMSnapshot: Sendable, Equatable {
    public var provider: LLMProvider = .openAICompatible
    public var baseURL: String
    public var apiKey: String
    public var prices: [String: ModelPrice] = [:]
    public var requestProviderCost: Bool = false

    public init(baseURL: String, apiKey: String, prices: [String: ModelPrice] = [:],
                requestProviderCost: Bool = false, provider: LLMProvider = .openAICompatible) {
        self.provider = provider
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.prices = prices
        self.requestProviderCost = requestProviderCost
    }
}

// MARK: - Spend & Pricing

public struct Spend: Codable, Sendable, Equatable {
    public var promptTokens: Int = 0
    public var completionTokens: Int = 0
    public var totalTokens: Int = 0
    public var usd: Double = 0
    public var calls: Int = 0
    public var unpricedCalls: Int = 0
    /// The part of `promptTokens` the provider served from its prompt cache.
    public var cachedPromptTokens: Int = 0

    public static let zero = Spend()

    public var priced: Bool { calls > unpricedCalls }
    public var flyingBlind: Bool { calls > 0 && unpricedCalls == calls }
    public var isEmpty: Bool { calls == 0 && totalTokens == 0 && usd == 0 }

    public static func + (lhs: Spend, rhs: Spend) -> Spend {
        Spend(promptTokens: lhs.promptTokens + rhs.promptTokens,
              completionTokens: lhs.completionTokens + rhs.completionTokens,
              totalTokens: lhs.totalTokens + rhs.totalTokens,
              usd: lhs.usd + rhs.usd,
              calls: lhs.calls + rhs.calls,
              unpricedCalls: lhs.unpricedCalls + rhs.unpricedCalls,
              cachedPromptTokens: lhs.cachedPromptTokens + rhs.cachedPromptTokens)
    }

    public static func += (lhs: inout Spend, rhs: Spend) { lhs = lhs + rhs }

    public static func sum(_ spends: [Spend]) -> Spend { spends.reduce(.zero, +) }

    public var tokensText: String {
        guard totalTokens > 0 else { return "—" }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: totalTokens)) ?? "\(totalTokens)"
    }

    public var costText: String {
        guard priced else { return "—" }
        if usd > 0 && usd < 0.001 { return String(format: "$%.5f", usd) }
        return String(format: "$%.3f", usd)
    }

    public init(promptTokens: Int = 0, completionTokens: Int = 0, totalTokens: Int = 0,
                usd: Double = 0, calls: Int = 0, unpricedCalls: Int = 0, cachedPromptTokens: Int = 0) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
        self.usd = usd
        self.calls = calls
        self.unpricedCalls = unpricedCalls
        self.cachedPromptTokens = cachedPromptTokens
    }

    private enum CodingKeys: String, CodingKey {
        case promptTokens, completionTokens, totalTokens, usd, calls, unpricedCalls, cachedPromptTokens
    }

    /// Spend saved before `cachedPromptTokens` existed decodes with none cached.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        promptTokens = try container.decode(Int.self, forKey: .promptTokens)
        completionTokens = try container.decode(Int.self, forKey: .completionTokens)
        totalTokens = try container.decode(Int.self, forKey: .totalTokens)
        usd = try container.decode(Double.self, forKey: .usd)
        calls = try container.decode(Int.self, forKey: .calls)
        unpricedCalls = try container.decode(Int.self, forKey: .unpricedCalls)
        cachedPromptTokens = try container.decodeIfPresent(Int.self, forKey: .cachedPromptTokens) ?? 0
    }
}

public nonisolated enum Pricing {
    public static func spend(model: String, usage: Usage?, prices: [String: ModelPrice]) -> Spend {
        let prompt = usage?.prompt_tokens ?? 0
        let completion = usage?.completion_tokens ?? 0
        let total = usage?.total_tokens ?? (prompt + completion)

        var result = Spend(promptTokens: prompt, completionTokens: completion,
                           totalTokens: total, usd: 0, calls: 1, unpricedCalls: 1,
                           cachedPromptTokens: usage?.cachedPromptTokens ?? 0)

        if let reported = usage?.cost {
            result.usd = reported
            result.unpricedCalls = 0
            return result
        }

        guard let price = lookup(model: model, in: prices), price.isSet else { return result }

        if prompt == 0 && completion == 0 && total > 0 {
            result.usd = Double(total) / 1_000_000 * price.inputPer1M
        } else {
            let inCost = Double(prompt) / 1_000_000 * price.inputPer1M
            let outCost = Double(completion) / 1_000_000 * price.outputPer1M
            result.usd = inCost + outCost
        }
        result.unpricedCalls = 0
        return result
    }

    public static func lookup(model: String, in prices: [String: ModelPrice]) -> ModelPrice? {
        if let exact = prices[model] { return exact }
        let wanted = model.lowercased()
        if let ci = prices.first(where: { $0.key.lowercased() == wanted })?.value { return ci }
        let tail = wanted.split(separator: "/").last.map(String.init) ?? wanted
        return prices.first { entry in
            let key = entry.key.lowercased()
            return key == tail || (key.split(separator: "/").last.map(String.init) ?? key) == tail
        }?.value
    }
}

/// A tool call an agent turn is about to run, reported to `AgentLoopObserver.onToolCallStarted`.
///
/// `id` is also the `id` of the `ToolCallTrace` the call completes with, so a host can match the two when a round
/// runs calls concurrently and they complete in any order. The model's own `callID` can't be relied on for that:
/// some endpoints repeat it or leave it empty.
public struct ToolCallStart: Sendable, Equatable, Identifiable {
    public var id: UUID
    /// The id the model gave the call (`ToolCall.id`).
    public var callID: String
    /// The tool's name as the model called it, which may be qualified (`server__tool`).
    public var name: String
    /// The call's arguments; a string holding what was sent when it wasn't a JSON object.
    public var arguments: JSONValue

    public init(id: UUID = UUID(), callID: String, name: String, arguments: JSONValue) {
        self.id = id
        self.callID = callID
        self.name = name
        self.arguments = arguments
    }
}

/// One tool call captured during an agent's run. A call reported to
/// `AgentLoopObserver.onToolCallStarted` keeps that start's `id`.
public struct ToolCallTrace: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID = UUID()
    public var name: String
    public var argsSummary: String
    public var resultSummary: String
    /// The full text returned by the tool, including whitespace. Older traces may only have a summary.
    /// Images and files stay on the tool message in the conversation.
    public var result: String?
    public var ms: String

    public init(
        id: UUID = UUID(),
        name: String,
        argsSummary: String,
        resultSummary: String,
        result: String? = nil,
        ms: String
    ) {
        self.id = id
        self.name = name
        self.argsSummary = argsSummary
        self.resultSummary = resultSummary
        self.result = result
        self.ms = ms
    }
}
