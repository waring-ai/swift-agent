import Foundation
import JavaScriptCore
import SwiftAgent

/// The Code Mode runner: loads the OCaml toplevel (`toplevel.js`) into a bare JavaScriptCore context and runs one
/// script, asking the engine for every tool call. See `CodeRunnerProtocol` for the messages.
///
/// The context is the boundary that matters: OCaml's `external` reaches any JavaScript primitive, including eval, so
/// the global object holds nothing but the toplevel and the two bridge functions. Nothing here can interrupt a script
/// that never returns; the engine kills the process instead.
public enum CodeRunner {
    /// Deep OCaml recursion compiles to deep JavaScript recursion.
    public static let stackBytes = 64 << 20

    /// The `swift-agent-ocaml` entry point: `swift-agent-ocaml <toplevel.js>`.
    public static func main(arguments: [String] = CommandLine.arguments) -> Never {
        signal(SIGPIPE, SIG_IGN)
        guard arguments.count == 2 else {
            FileHandle.standardError.write(Data("usage: swift-agent-ocaml <toplevel.js>\n".utf8))
            exit(64)
        }
        let path = arguments[1]
        let thread = Thread {
            exit(CodeRunnerSession(channel: StandardIOChannel()).run(toplevelPath: path))
        }
        thread.stackSize = stackBytes
        thread.start()
        while true {
            sleep(.max)
        }
    }
}

/// Where a session reads and writes protocol messages.
public protocol CodeRunnerChannel: AnyObject {
    /// Blocks until the next message; nil once the engine has gone.
    func read() -> CodeRunnerMessage?
    func write(_ message: CodeRunnerMessage) throws
}

/// Runs one script. Everything happens on the calling thread, which needs `CodeRunner.stackBytes` of stack.
public final class CodeRunnerSession {
    // MARK: - Properties

    private let channel: CodeRunnerChannel
    private var sequence = 0

    // MARK: - Init

    public init(channel: CodeRunnerChannel) {
        self.channel = channel
    }

    // MARK: - Running

    /// Returns the process exit status: 0 once `done` is sent or the engine has gone.
    public func run(toplevelPath: String) -> Int32 {
        let loadStart = Date()
        guard let script = try? String(contentsOfFile: toplevelPath, encoding: .utf8) else {
            return fail("The OCaml toplevel could not be read.")
        }
        guard let context = JSContext() else {
            return fail("JavaScriptCore could not create a context.")
        }
        var exception: String?
        context.exceptionHandler = { _, value in
            exception = value?.toString() ?? "A JavaScript exception."
        }
        context.evaluateScript(script)
        if let exception {
            return fail("The OCaml toplevel failed to load: \(exception)")
        }
        guard context.objectForKeyedSubscript("ocamlProtocol")?.toInt32() == Int32(CodeRunnerProtocol.version),
              let initialize = function(context, "ocamlInit"),
              let check = function(context, "ocamlCheck"),
              let execute = function(context, "ocamlExec")
        else {
            return fail("The OCaml toplevel does not match this runner.")
        }
        // Scripts must not reach anything but the bridge; the toplevel's own names are harmless.
        context.evaluateScript("delete globalThis.console;")
        installBridge(context)
        do {
            try channel.write(.hello(loadMs: milliseconds(since: loadStart)))
        } catch {
            return 0
        }

        guard let request = channel.read() else {
            return 0
        }
        guard request.type == .run, let prelude = request.prelude, let source = request.source else {
            return fail("Expected a run message.")
        }
        var timings: [String: Int] = [:]
        var start = Date()
        let preludeReply = call(initialize, [prelude], exception: &exception)
        timings["prelude"] = milliseconds(since: start)
        guard preludeReply["status"].string == "ok" else {
            let detail = preludeReply["detail"].string ?? exception ?? "The tool modules failed to load."
            return finish(status: "error", detail: "The generated tool modules did not compile. \(detail)", timings: timings)
        }
        start = Date()
        let checkReply = call(check, [source], exception: &exception)
        timings["check"] = milliseconds(since: start)
        guard checkReply["status"].string == "ok" else {
            if checkReply["status"].string == "type_error" {
                return finish(status: "type_error", detail: checkReply["detail"].string ?? "", timings: timings)
            }
            return finish(status: "error", detail: exception ?? "The script could not be checked.", timings: timings)
        }
        var checked = CodeRunnerMessage(type: .checked)
        checked.timings = timings
        do {
            try channel.write(checked)
        } catch {
            return 0
        }

        start = Date()
        let answerBytes = request.answerBytes ?? 65_536
        let stdoutBytes = request.stdoutBytes ?? 262_144
        let reply = call(execute, [source, answerBytes, stdoutBytes], exception: &exception)
        timings["exec"] = milliseconds(since: start)
        var done = CodeRunnerMessage(type: .done)
        done.status = reply["status"].string ?? "error"
        done.detail = reply["detail"].string.flatMap { $0.isEmpty ? nil : $0 } ?? (reply == .null ? exception : nil)
        done.answers = reply["answers"].string ?? ""
        done.stdout = reply["stdout"].string ?? ""
        done.answersTruncated = reply["answersTruncated"].bool ?? false
        done.stdoutTruncated = reply["stdoutTruncated"].bool ?? false
        done.timings = timings
        try? channel.write(done)
        return 0
    }

    // MARK: - Bridge

    private func installBridge(_ context: JSContext) {
        let single: @convention(block) (String, String) -> String = { [unowned self] name, args in
            self.callTool(name: name, args: args)
        }
        let batch: @convention(block) (String) -> String = { [unowned self] request in
            self.callTools(request)
        }
        context.setObject(single, forKeyedSubscript: "portalCall" as NSString)
        context.setObject(batch, forKeyedSubscript: "portalCallAll" as NSString)
    }

    private func callTool(name: String, args: String) -> String {
        sequence += 1
        var message = CodeRunnerMessage(type: .call)
        message.seq = sequence
        message.name = name
        message.args = (try? JSONDecoder().decode(JSONValue.self, from: Data(args.utf8))) ?? .object([:])
        send(message)
        return envelope(awaitResults(sequence, count: 1)[0])
    }

    private func callTools(_ request: String) -> String {
        let items = (try? JSONDecoder().decode([CodeRunnerMessage.Call].self, from: Data(request.utf8))) ?? []
        guard !items.isEmpty else {
            return "[]"
        }
        sequence += 1
        var message = CodeRunnerMessage(type: .callAll)
        message.seq = sequence
        message.calls = items
        send(message)
        return "[" + awaitResults(sequence, count: items.count).map(envelope).joined(separator: ",") + "]"
    }

    /// Reads result lines for `seq` until all `count` arrived. Exits when the engine has gone: no one is left to answer.
    private func awaitResults(_ seq: Int, count: Int) -> [CodeRunnerMessage] {
        var results = [CodeRunnerMessage?](repeating: nil, count: count)
        var received = 0
        while received < count {
            guard let message = channel.read() else {
                exit(0)
            }
            guard message.type == .result, message.seq == seq else {
                continue
            }
            let index = message.index ?? 0
            guard results.indices.contains(index), results[index] == nil else {
                continue
            }
            results[index] = message
            received += 1
        }
        return results.compactMap { $0 }
    }

    private func envelope(_ result: CodeRunnerMessage) -> String {
        let value: JSONValue = result.ok == true
            ? .object(["ok": .bool(true), "text": .string(result.text ?? "")])
            : .object(["ok": .bool(false), "error": .string(result.error ?? "The tool failed.")])
        guard let data = try? JSONEncoder().encode(value) else {
            return #"{"ok":false,"error":"The tool failed."}"#
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func send(_ message: CodeRunnerMessage) {
        do {
            try channel.write(message)
        } catch {
            exit(0)
        }
    }

    // MARK: - Helpers

    private func function(_ context: JSContext, _ name: String) -> JSValue? {
        guard let value = context.objectForKeyedSubscript(name), !value.isUndefined, !value.isNull else {
            return nil
        }
        return value
    }

    /// Calls a toplevel function and decodes the JSON string it returns; `.null` when it threw.
    private func call(_ function: JSValue, _ arguments: [Any], exception: inout String?) -> JSONValue {
        exception = nil
        guard let text = function.call(withArguments: arguments)?.toString(), exception == nil,
              let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        else {
            return .null
        }
        return value
    }

    private func finish(status: String, detail: String, timings: [String: Int]) -> Int32 {
        var done = CodeRunnerMessage(type: .done)
        done.status = status
        done.detail = detail
        done.answers = ""
        done.stdout = ""
        done.timings = timings
        try? channel.write(done)
        return 0
    }

    /// Reports a runner that can't work at all on stderr, which the engine keeps for the run's record.
    private func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return 1
    }

    private func milliseconds(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000)
    }
}

/// Newline-delimited JSON on stdin and stdout. Only protocol messages are ever written to stdout.
final class StandardIOChannel: CodeRunnerChannel {
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    func read() -> CodeRunnerMessage? {
        while let line = readLine(strippingNewline: true) {
            if let message = try? decoder.decode(CodeRunnerMessage.self, from: Data(line.utf8)) {
                return message
            }
        }
        return nil
    }

    func write(_ message: CodeRunnerMessage) throws {
        var data = try encoder.encode(message)
        data.append(10)
        try FileHandle.standardOutput.write(contentsOf: data)
    }
}
