import Foundation

/// A Code Mode run: its script, what it printed, and every tool call it made.
public struct CodeRunRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var status: CodeRunStatus
    public var source: String
    /// The compiler error, the uncaught exception or the reason the run stopped.
    public var detail: String?
    /// What the toplevel printed: `val` bindings with their types and values, and uncaught exceptions.
    public var answers: String
    public var stdout: String
    public var answersTruncated: Bool
    public var stdoutTruncated: Bool
    public var calls: [CodeRunCall]
    /// Calls past the record's limit are counted but not kept.
    public var droppedCalls: Int
    /// The generated tool modules the script was given.
    public var modules: [String]
    public var startedAt: Date
    public var durationMs: Int?
    /// Milliseconds by phase: spawn, load, prelude, check, exec.
    public var timings: [String: Int]

    public init(id: String, source: String, modules: [String], startedAt: Date = Date()) {
        self.id = id
        self.source = source
        self.modules = modules
        self.startedAt = startedAt
        status = .running
        answers = ""
        stdout = ""
        answersTruncated = false
        stdoutTruncated = false
        calls = []
        droppedCalls = 0
        timings = [:]
    }

    public var callCount: Int { calls.count + droppedCalls }
    public var failedCalls: Int { calls.filter { $0.ok == false }.count }
}
