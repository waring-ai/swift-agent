import Foundation
import SwiftAgent

/// Calls one of the agent's tools for a script: the provider's `executeResult`.
typealias CodeModeInvoke = @Sendable (_ name: String, _ arguments: JSONValue) async throws -> AgentToolResult

/// One script's run: the conversation with its runner, the tool calls it makes, and the record they leave.
final class CodeRunExecution: @unchecked Sendable {
    // MARK: - Properties

    private let lock = NSLock()
    private var record: CodeRunRecord
    private let prelude: String
    /// The tools the script may call.
    private let allowed: Set<String>
    private let invoke: CodeModeInvoke
    private let names: CodeModeToolNames
    private let seconds: Double
    private let limits: CodeModeLimits
    private let runner: any CodeScriptRunner
    private var start = Date()
    private var deadline = Date()
    // Guarded by `lock`.
    private var connection: (any CodeRunnerConnection)?
    private var stopped: (status: CodeRunStatus, detail: String)?
    /// What to do when the run stops: give up the tool calls in flight.
    private var stopHandlers: [UUID: @Sendable () -> Void] = [:]
    private var mediaParts: [ChatContentPart] = []
    private var mediaBytes = 0
    private var callCount = 0
    private var batchCount = 0

    /// The images and files the script's tools returned, which go back with the run's summary.
    var media: [ChatContentPart] { lock.withLock { mediaParts } }

    // MARK: - Init

    init(
        record: CodeRunRecord,
        prelude: String,
        allowed: Set<String>,
        invoke: @escaping CodeModeInvoke,
        names: CodeModeToolNames,
        seconds: Double,
        limits: CodeModeLimits,
        runner: any CodeScriptRunner
    ) {
        self.record = record
        self.prelude = prelude
        self.allowed = allowed
        self.invoke = invoke
        self.names = names
        self.seconds = seconds
        self.limits = limits
        self.runner = runner
    }

    // MARK: - Running

    func run() async -> CodeRunRecord {
        start = Date()
        deadline = start.addingTimeInterval(seconds)
        record.startedAt = start
        await withTaskCancellationHandler {
            await converse()
        } onCancel: {
            self.stop(.cancelled, "The run was cancelled.")
        }
        lock.withLock { connection }?.terminate()
        // A run that reported `done` keeps its outcome even if a stop raced it.
        if record.status == .running, let stopped = lock.withLock({ stopped }) {
            record.status = stopped.status
            record.detail = stopped.detail
        }
        if record.status == .running {
            record.status = .crashed
            record.detail = "The Code Mode runner stopped unexpectedly."
        }
        record.durationMs = milliseconds()
        return lock.withLock { record }
    }

    /// Ends the run with `status`, killing the runner and giving up its tool calls. The first reason wins.
    func stop(_ status: CodeRunStatus, _ detail: String) {
        let (connection, handlers) = lock.withLock { () -> ((any CodeRunnerConnection)?, [@Sendable () -> Void]) in
            if stopped == nil {
                stopped = (status, detail)
            }
            let handlers = Array(stopHandlers.values)
            stopHandlers = [:]
            return (self.connection, handlers)
        }
        connection?.terminate()
        handlers.forEach { $0() }
    }

    private func converse() async {
        guard lock.withLock({ stopped }) == nil else {
            return
        }
        let spawnStart = Date()
        let connection: any CodeRunnerConnection
        do {
            connection = try await runner.start()
        } catch {
            stop(.crashed, "The Code Mode runner could not start. \(Self.message(error))")
            return
        }
        record.timings["spawn"] = Int(Date().timeIntervalSince(spawnStart) * 1000)
        let alreadyStopped = lock.withLock { () -> Bool in
            self.connection = connection
            return stopped != nil
        }
        if alreadyStopped {
            connection.terminate()
            return
        }
        let watchdog = Task { [weak self, limits, deadline, seconds] in
            while !Task.isCancelled {
                if Date() >= deadline {
                    self?.stop(.timeout, "The script did not finish within \(Int(seconds)) s and was stopped.")
                    return
                }
                if let footprint = connection.memoryFootprint(), footprint > limits.memoryBytes {
                    self?.stop(.memoryLimit, "The script used more than \(limits.memoryBytes >> 20) MB and was stopped.")
                    return
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        await talk(connection)
        watchdog.cancel()
    }

    private func talk(_ connection: any CodeRunnerConnection) async {
        var checked = false
        do {
            for try await message in connection.messages {
                switch message.type {
                case .hello:
                    guard message.v == CodeRunnerProtocol.version else {
                        return stop(.crashed, "The Code Mode runner does not match this version of swift-agent.")
                    }
                    record.timings.merge(message.timings ?? [:]) { _, new in new }
                    let run = CodeRunnerMessage.run(
                        prelude: prelude,
                        source: record.source,
                        answerBytes: limits.answerBytes,
                        stdoutBytes: limits.stdoutBytes
                    )
                    try await connection.send(run)
                case .checked:
                    checked = true
                    record.timings.merge(message.timings ?? [:]) { _, new in new }
                case .call:
                    // The runner only asks for tools once the whole script type-checked; anything else isn't trusted.
                    guard checked, let seq = message.seq, let name = message.name else {
                        return stop(.crashed, "The Code Mode runner called a tool before its script was checked.")
                    }
                    let outcome = await perform(name, message.args ?? .object([:]), batch: nil)
                    try await connection.send(.result(seq: seq, outcome))
                case .callAll:
                    guard checked, let seq = message.seq, let calls = message.calls else {
                        return stop(.crashed, "The Code Mode runner called a tool before its script was checked.")
                    }
                    try await performBatch(calls, seq: seq, connection: connection)
                case .done:
                    return finish(message)
                case .run, .result:
                    continue
                }
            }
            await recordFailure(connection, nil)
        } catch {
            await recordFailure(connection, error)
        }
    }

    private func recordFailure(_ connection: any CodeRunnerConnection, _ error: Error?) async {
        guard lock.withLock({ stopped }) == nil else {
            return
        }
        var detail = error.map(Self.message) ?? "The Code Mode runner stopped unexpectedly."
        if let diagnostics = await connection.diagnostics() {
            detail += "\n" + String(diagnostics.suffix(2000))
        }
        stop(.crashed, detail)
    }

    private func finish(_ message: CodeRunnerMessage) {
        record.timings.merge(message.timings ?? [:]) { _, new in new }
        record.answers = message.answers ?? ""
        record.stdout = message.stdout ?? ""
        record.answersTruncated = message.answersTruncated ?? false
        record.stdoutTruncated = message.stdoutTruncated ?? false
        switch message.status {
        case "ok":
            record.status = .ok
        case "exception":
            record.status = .exception
            let exception = record.answers.components(separatedBy: "\n").last { $0.hasPrefix("Exception:") }
            record.detail = exception ?? "The script raised an exception."
        case "type_error":
            record.status = .typeError
            record.detail = message.detail
        default:
            record.status = .error
            record.detail = message.detail ?? "The script failed."
        }
    }

    // MARK: - Tool calls

    private func perform(_ name: String, _ arguments: JSONValue, batch: Int?) async -> Result<String, CodeModeError> {
        let number = lock.withLock { () -> Int in
            callCount += 1
            return callCount
        }
        let stored = Self.stored(arguments, limit: limits.storedArgumentBytes)
        var call = CodeRunCall(number: number, batch: batch, name: name, arguments: stored, startMs: milliseconds())
        let outcome = await invokeTool(name, arguments)
        call.durationMs = milliseconds() - call.startMs
        switch outcome {
        case .success(let text):
            let kept = Self.clip(text, limits.storedResultBytes)
            call.ok = true
            call.result = kept
            call.truncated = kept.utf8.count < text.utf8.count
        case .failure(let failure):
            call.ok = false
            call.error = String(failure.message.prefix(4096))
        }
        lock.withLock {
            if record.calls.count < limits.storedCalls {
                record.calls.append(call)
            } else {
                record.droppedCalls += 1
            }
        }
        return outcome
    }

    private func invokeTool(_ name: String, _ arguments: JSONValue) async -> Result<String, CodeModeError> {
        guard allowed.contains(name) else {
            return .failure(CodeModeError("\(name) is not an available tool. Find tools with \(names.searchTools)."))
        }
        guard arguments.object != nil else {
            return .failure(CodeModeError("Tool arguments must be a JSON object."))
        }
        guard deadline.timeIntervalSinceNow >= 1 else {
            return .failure(CodeModeError("The run is out of time."))
        }
        guard let outcome = await callUnlessStopped(name, arguments) else {
            return .failure(CodeModeError("The run was stopped."))
        }
        let result: AgentToolResult
        switch outcome {
        case .success(let value):
            result = value
        case .failure(let error):
            return .failure(CodeModeError(Self.message(error)))
        }
        do {
            try keepMedia(of: result)
        } catch {
            return .failure(CodeModeError(Self.message(error)))
        }
        let text = result.text
        // swift-agent tools report a failure as text that starts with ERROR, which the script sees as Tool_error.
        if text.hasPrefix("ERROR") {
            let message = text.dropFirst("ERROR".count).drop { $0 == ":" || $0 == " " }
            return .failure(CodeModeError(message.isEmpty ? "The tool failed." : String(message)))
        }
        return .success(text)
    }

    /// The tool's result, or nil when the run stopped first, in which case the call is cancelled.
    private func callUnlessStopped(_ name: String, _ arguments: JSONValue) async -> Result<AgentToolResult, Error>? {
        let invoke = invoke
        let call = Task { try await invoke(name, arguments) }
        let gate = ResumeOnce<Result<AgentToolResult, Error>?>()
        let token = UUID()
        return await withCheckedContinuation { continuation in
            gate.arm(continuation)
            let abandon: @Sendable () -> Void = {
                call.cancel()
                gate.resume(nil)
            }
            let isStopped = lock.withLock { () -> Bool in
                guard stopped == nil else {
                    return true
                }
                stopHandlers[token] = abandon
                return false
            }
            if isStopped {
                abandon()
                return
            }
            Task { [weak self] in
                let result = await call.result
                self?.lock.withLock { _ = self?.stopHandlers.removeValue(forKey: token) }
                gate.resume(result)
            }
        }
    }

    private func keepMedia(of result: AgentToolResult) throws {
        let media = result.parts.filter { $0.attachment != nil }
        guard !media.isEmpty else {
            return
        }
        let bytes = media.reduce(0) { total, part in
            guard case .data(let data) = part.attachment?.source else {
                return total
            }
            return total + data.count
        }
        try lock.withLock {
            guard bytes <= limits.mediaBytes - mediaBytes else {
                throw CodeModeError("The run's tools returned more images and files than it may keep.")
            }
            mediaBytes += bytes
            mediaParts.append(contentsOf: media)
        }
    }

    /// Runs a `Portal.all` batch at most `parallelCalls` at a time, sending each result as it arrives.
    private func performBatch(
        _ calls: [CodeRunnerMessage.Call],
        seq: Int,
        connection: any CodeRunnerConnection
    ) async throws {
        guard calls.count <= limits.batchCalls else {
            let failure = CodeModeError("Portal.all takes at most \(limits.batchCalls) calls.")
            for index in calls.indices {
                try await connection.send(.result(seq: seq, index: index, .failure(failure)))
            }
            return
        }
        let batch = lock.withLock { () -> Int in
            batchCount += 1
            return batchCount
        }
        try await withThrowingTaskGroup(of: (Int, Result<String, CodeModeError>).self) { group in
            var next = 0
            func startNext() {
                let index = next
                let call = calls[index]
                next += 1
                group.addTask { (index, await self.perform(call.name, call.args, batch: batch)) }
            }
            while next < min(calls.count, limits.parallelCalls) {
                startNext()
            }
            while let (index, outcome) = try await group.next() {
                try await connection.send(.result(seq: seq, index: index, outcome))
                if next < calls.count {
                    startNext()
                }
            }
        }
        lock.withLock { record.calls.sort { $0.number < $1.number } }
    }

    // MARK: - Helpers

    private func milliseconds() -> Int {
        Int(Date().timeIntervalSince(start) * 1000)
    }

    static func message(_ error: Error) -> String {
        switch error {
        case let error as CodeModeError:
            return error.message
        case let error as AgentToolUnavailableError:
            return error.description
        case is CancellationError:
            return "The tool call was cancelled."
        default:
            return (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private static func stored(_ arguments: JSONValue, limit: Int) -> JSONValue {
        let size = (try? JSONEncoder().encode(arguments).count) ?? 0
        return size <= limit ? arguments : .object(["(not kept)": .string("\(size) bytes of arguments")])
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        guard text.utf8.count > limit else {
            return text
        }
        return String(text.utf8.prefix(limit)) ?? String(text.prefix(limit / 4))
    }
}

/// A continuation that is resumed by whichever of several racers gets there first.
private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?
    private var isResumed = false

    func arm(_ continuation: CheckedContinuation<Value, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    func resume(_ value: Value) {
        let continuation = lock.withLock { () -> CheckedContinuation<Value, Never>? in
            guard !isResumed else {
                return nil
            }
            isResumed = true
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(returning: value)
    }
}
