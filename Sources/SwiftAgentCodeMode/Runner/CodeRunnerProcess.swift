#if os(macOS)
import Darwin
import Foundation

/// A runner child process speaking newline-delimited JSON on stdin and stdout. It gets an empty environment, `/` as
/// its working directory and its own process group, and is killed with SIGKILL: a script stuck in a loop never yields.
final class CodeRunnerProcess: CodeRunnerConnection, @unchecked Sendable {
    // MARK: - Properties

    static let maxLineBytes = 8 << 20
    static let stderrBytes = 8 * 1024

    let messages: AsyncThrowingStream<CodeRunnerMessage, Error>
    let pid: pid_t
    private let continuation: AsyncThrowingStream<CodeRunnerMessage, Error>.Continuation
    private let queue = DispatchQueue(label: "swift-agent.code-runner")
    private let writeQueue = DispatchQueue(label: "swift-agent.code-runner-write")
    private let input: FileHandle
    private let output: FileHandle
    private let errors: FileHandle
    // Mutated only on `queue`.
    private var buffer = Data()
    private var stderrTail = Data()
    private var finished = false
    private var exited = false
    private var outputEnded = false

    // MARK: - Init

    init(executable: String, arguments: [String]) throws {
        let child = try ChildProcess.spawn(executable, arguments: arguments, environment: [:], directory: "/")
        pid = child.pid
        input = child.input
        output = child.output
        errors = child.errors
        var continuation: AsyncThrowingStream<CodeRunnerMessage, Error>.Continuation?
        messages = AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation = $0 }
        // The stream calls its build closure before returning.
        self.continuation = continuation!
        output.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.queue.async { self?.receive(data) }
        }
        errors.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            self?.queue.async { self?.receiveError(data) }
        }
        let pid = child.pid
        Thread.detachNewThread { [weak self] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
            let code = (status & 0x7f) == 0 ? Int((status >> 8) & 0xff) : -Int(status & 0x7f)
            self?.queue.async { self?.processExited(code) }
        }
    }

    deinit {
        output.readabilityHandler = nil
        errors.readabilityHandler = nil
        if !exited {
            kill(-pid, SIGKILL)
        }
    }

    // MARK: - CodeRunnerConnection

    func send(_ message: CodeRunnerMessage) async throws {
        var data = try JSONEncoder().encode(message)
        data.append(10)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async { [input] in
                do {
                    try input.write(contentsOf: data)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: CodeModeError("The Code Mode runner stopped reading its input."))
                }
            }
        }
    }

    func terminate() {
        kill(-pid, SIGKILL)
        queue.async { self.finish(CodeModeError("The Code Mode runner was stopped.")) }
    }

    func memoryFootprint() -> UInt64? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return status == 0 ? info.ri_phys_footprint : nil
    }

    func diagnostics() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async {
                let text = String(decoding: self.stderrTail, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: text.isEmpty ? nil : text)
            }
        }
    }

    // MARK: - Helpers

    private func receive(_ data: Data) {
        guard !finished else {
            return
        }
        guard !data.isEmpty else {
            output.readabilityHandler = nil
            outputEnded = true
            if exited {
                finish(CodeModeError("The Code Mode runner exited."))
            }
            return
        }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<newline]
            defer { buffer.removeSubrange(buffer.startIndex...newline) }
            guard let message = try? JSONDecoder().decode(CodeRunnerMessage.self, from: line) else {
                kill(-pid, SIGKILL)
                finish(CodeModeError("The Code Mode runner sent an unreadable message."))
                return
            }
            continuation.yield(message)
        }
        if buffer.count > Self.maxLineBytes {
            kill(-pid, SIGKILL)
            finish(CodeModeError("The Code Mode runner sent a message over 8 MB."))
        }
    }

    private func receiveError(_ data: Data) {
        guard !data.isEmpty else {
            errors.readabilityHandler = nil
            return
        }
        stderrTail.append(data)
        if stderrTail.count > Self.stderrBytes {
            stderrTail.removeFirst(stderrTail.count - Self.stderrBytes)
        }
    }

    private func processExited(_ code: Int) {
        exited = true
        // The runner exits right after its last message, which may still be on its way from the pipe: finish once
        // stdout reaches its end, or shortly after if something else holds the pipe open.
        let reason = code >= 0 ? "exited with status \(code)" : "was stopped by signal \(-code)"
        let error = CodeModeError("The Code Mode runner \(reason).")
        if outputEnded {
            finish(error)
        } else {
            queue.asyncAfter(deadline: .now() + 1) { self.finish(error) }
        }
    }

    private func finish(_ error: CodeModeError) {
        guard !finished else {
            return
        }
        finished = true
        output.readabilityHandler = nil
        try? input.close()
        continuation.finish(throwing: error)
    }
}
#endif
