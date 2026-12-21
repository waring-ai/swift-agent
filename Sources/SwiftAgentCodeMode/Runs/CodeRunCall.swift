import Foundation
import SwiftAgent

/// One tool call a script made.
public struct CodeRunCall: Codable, Equatable, Sendable {
    /// 1-based, in the order calls were made.
    public var number: Int
    /// The `Portal.all` batch this call belonged to, numbered from 1.
    public var batch: Int?
    public var name: String
    public var arguments: JSONValue
    /// Milliseconds from the start of the run.
    public var startMs: Int
    public var durationMs: Int?
    public var ok: Bool?
    public var result: String?
    public var error: String?
    /// Whether `result` holds only the start of what the tool returned.
    public var truncated: Bool

    public init(number: Int, batch: Int?, name: String, arguments: JSONValue, startMs: Int) {
        self.number = number
        self.batch = batch
        self.name = name
        self.arguments = arguments
        self.startMs = startMs
        truncated = false
    }
}
