import Foundation

/// Starts Code Mode runners, one per script. `ProcessCodeRunner` runs each in its own process; tests and hosts with
/// other isolation substitute their own.
public protocol CodeScriptRunner: Sendable {
    func start() async throws -> any CodeRunnerConnection
}

/// One runner running one script, speaking `CodeRunnerMessage`s.
public protocol CodeRunnerConnection: AnyObject, Sendable {
    /// Messages from the runner; finishes, possibly with an error, when the runner exits or is terminated.
    var messages: AsyncThrowingStream<CodeRunnerMessage, Error> { get }
    func send(_ message: CodeRunnerMessage) async throws
    /// Stops the runner at once. A script stuck in a loop can't be interrupted any other way.
    func terminate()
    /// The runner's physical memory footprint in bytes, when it can be measured.
    func memoryFootprint() -> UInt64?
    /// The end of what the runner wrote to stderr.
    func diagnostics() async -> String?
}
