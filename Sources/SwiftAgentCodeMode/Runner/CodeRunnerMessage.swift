import Foundation
import SwiftAgent

/// The wire protocol between the engine and the Code Mode runner (`swift-agent-ocaml`): one JSON object per line on
/// the runner's stdin and stdout, one script per process.
///
///     runner → engine  hello    {v, loadMs}
///     engine → runner  run      {prelude, source, answerBytes, stdoutBytes}
///     runner → engine  checked  {timings}                once the whole script type-checked; never after a type error
///     runner → engine  call     {seq, name, args}        or callAll {seq, calls}; each blocks the script until answered
///     engine → runner  result   {seq, index?, ok, text | error}   one line per call, batch items carry their index
///     runner → engine  done     {status, detail, answers, stdout, …, timings}
///
/// The engine treats a call before `checked`, a malformed line or an exit before `done` as a crash, and kills the
/// runner at its deadline. Bump `version` together with `ocamlProtocol` in CodeMode/ocaml/portal_top.ml.
public enum CodeRunnerProtocol {
    public static let version = 1
}

/// One line of the runner protocol.
public struct CodeRunnerMessage: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case hello, run, checked, call, callAll, result, done
    }

    /// One call of a `callAll` batch.
    public struct Call: Codable, Equatable, Sendable {
        public var name: String
        public var args: JSONValue

        public init(name: String, args: JSONValue) {
            self.name = name
            self.args = args
        }
    }

    public var type: Kind
    public var v: Int?
    public var prelude: String?
    public var source: String?
    public var answerBytes: Int?
    public var stdoutBytes: Int?
    public var seq: Int?
    public var name: String?
    public var args: JSONValue?
    public var calls: [Call]?
    public var index: Int?
    public var ok: Bool?
    public var text: String?
    public var error: String?
    /// `done`: ok, exception, error or type_error.
    public var status: String?
    public var detail: String?
    public var answers: String?
    public var stdout: String?
    public var answersTruncated: Bool?
    public var stdoutTruncated: Bool?
    /// Milliseconds by phase: load, prelude, check, exec.
    public var timings: [String: Int]?

    public init(type: Kind) {
        self.type = type
    }

    public static func hello(loadMs: Int) -> Self {
        var message = Self(type: .hello)
        message.v = CodeRunnerProtocol.version
        message.timings = ["load": loadMs]
        return message
    }

    public static func run(prelude: String, source: String, answerBytes: Int, stdoutBytes: Int) -> Self {
        var message = Self(type: .run)
        message.prelude = prelude
        message.source = source
        message.answerBytes = answerBytes
        message.stdoutBytes = stdoutBytes
        return message
    }

    public static func result(seq: Int, index: Int? = nil, _ outcome: Result<String, CodeModeError>) -> Self {
        var message = Self(type: .result)
        message.seq = seq
        message.index = index
        switch outcome {
        case .success(let text):
            message.ok = true
            message.text = text
        case .failure(let failure):
            message.ok = false
            message.error = failure.message
        }
        return message
    }
}
