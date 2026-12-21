import Foundation
import SwiftAgent

/// The text Code Mode tools return to the model: short summaries first, details on request.
struct CodeModeReport {
    static let summaryCallLines = 20
    static let inspectBytes = 200 * 1024

    let names: CodeModeToolNames

    // MARK: run_ocaml

    func summary(_ record: CodeRunRecord, bindings: CodeModeBindings? = nil) -> String {
        var lines = [Self.headline(record)]
        if record.status == .typeError {
            lines.append(Self.annotate(record.detail ?? "", source: record.source))
            if let hint = bindings.flatMap({ hint(record.detail ?? "", bindings: $0) }) { lines.append(hint) }
            return lines.joined(separator: "\n")
        }
        if let detail = record.detail, !detail.isEmpty, record.status != .ok {
            lines.append(record.status == .error ? Self.annotate(detail, source: record.source) : detail)
        }
        if !record.stdout.isEmpty {
            lines.append("--- stdout ---")
            lines.append(clip(record.stdout, .max, truncated: record.stdoutTruncated))
        }
        if !record.answers.isEmpty {
            lines.append("--- values ---")
            lines.append(clip(record.answers, .max, truncated: record.answersTruncated))
        }
        if record.callCount > 0 {
            lines.append("--- calls ---")
            lines += Self.callLines(record).prefix(Self.summaryCallLines)
            if Self.callLines(record).count > Self.summaryCallLines { lines.append("…") }
            lines.append("Details: \(names.inspectRun) {\"run_id\":\"\(record.id)\"}")
        }
        return lines.joined(separator: "\n")
    }

    static func headline(_ record: CodeRunRecord) -> String {
        let seconds = String(format: "%.2f s", Double(record.durationMs ?? 0) / 1000)
        let status: String
        switch record.status {
        case .ok: status = "ok"
        case .exception: status = "uncaught exception"
        case .error: status = "error"
        case .typeError: return "run \(record.id) · type error · no tools were called"
        case .timeout: status = "timed out"
        case .cancelled: status = "cancelled"
        case .memoryLimit: status = "stopped: memory limit"
        case .crashed: status = "runner failed"
        case .running: status = "running"
        }
        var line = "run \(record.id) · \(status) · \(seconds) · \(Self.plural(record.callCount, "tool call"))"
        if record.failedCalls > 0 { line += " (\(record.failedCalls) failed)" }
        if record.status != .ok, record.callCount > 0 { line += " made before it stopped" }
        return line
    }

    /// One line per call; the calls of one `Portal.all` batch share a line.
    static func callLines(_ record: CodeRunRecord) -> [String] {
        var lines: [String] = [], index = 0
        let calls = record.calls
        while index < calls.count {
            let call = calls[index]
            if let batch = call.batch {
                var end = index
                while end + 1 < calls.count, calls[end + 1].batch == batch { end += 1 }
                let group = calls[index...end]
                let names = Dictionary(grouping: group, by: \.name).sorted { $0.key < $1.key }
                    .map { $0.value.count > 1 ? "\($0.key) ×\($0.value.count)" : $0.key }
                let failed = group.filter { $0.ok == false }.count
                let duration = group.map { $0.startMs + ($0.durationMs ?? 0) }.max()! - group.map(\.startMs).min()!
                lines.append("#\(group.first!.number)-\(group.last!.number) Portal.all [\(names.joined(separator: ", "))] \(duration) ms "
                             + (failed == 0 ? "ok" : "\(failed) failed"))
                index = end + 1
            } else {
                lines.append("#\(call.number) \(call.name) \(call.durationMs ?? 0) ms " + Self.outcome(call))
                index += 1
            }
        }
        if record.droppedCalls > 0 { lines.append("… and \(record.droppedCalls) more calls not kept") }
        return lines
    }

    private static func outcome(_ call: CodeRunCall) -> String {
        switch call.ok {
        case true?: return "ok"
        case false?: return "failed: " + String((call.error ?? "").prefix(200))
        case nil: return "unfinished"
        }
    }

    /// Puts the source line and a caret under the characters an OCaml error points at.
    static func annotate(_ detail: String, source: String) -> String {
        let pattern = #"Line (\d+), characters (\d+)-(\d+)"#
        guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(in: detail, range: NSRange(detail.startIndex..., in: detail)),
              let lineRange = Range(match.range(at: 1), in: detail), let startRange = Range(match.range(at: 2), in: detail),
              let endRange = Range(match.range(at: 3), in: detail),
              let number = Int(detail[lineRange]), let start = Int(detail[startRange]), let end = Int(detail[endRange]) else { return detail }
        let lines = source.components(separatedBy: "\n")
        guard lines.indices.contains(number - 1) else { return detail }
        let line = lines[number - 1], prefix = "\(number) | "
        guard start <= line.count else { return detail }
        let caret = String(repeating: " ", count: prefix.count + start) + String(repeating: "^", count: max(1, min(end, line.count) - start))
        var parts = detail.components(separatedBy: "\n")
        parts.insert(contentsOf: [prefix + line, caret], at: 1)
        return parts.joined(separator: "\n")
    }

    /// Names what exists when a script used a module or function the catalog does not have.
    func hint(_ detail: String, bindings: CodeModeBindings) -> String? {
        let text = detail as NSString
        if let match = try? NSRegularExpression(pattern: #"Unbound module ([A-Za-z0-9_]+)"#).firstMatch(in: detail, range: NSRange(location: 0, length: text.length)) {
            let name = text.substring(with: match.range(at: 1))
            if let module = bindings.module(named: name), module != name { return "Did you mean \(module)?" }
            let modules = bindings.modules.map(\.name)
            return modules.isEmpty ? "No tools are available to Code Mode." : "Tool modules: " + modules.joined(separator: ", ") + "."
        }
        if let match = try? NSRegularExpression(pattern: #"Unbound value ([A-Za-z0-9_]+)\.([A-Za-z0-9_']+)"#).firstMatch(in: detail, range: NSRange(location: 0, length: text.length)),
           let module = bindings.module(named: text.substring(with: match.range(at: 1))) {
            let functions = bindings.functions(inModule: module).map(\.name)
            let listed = functions.prefix(40).joined(separator: ", ") + (functions.count > 40 ? ", …" : "")
            return "\(module) has: \(listed). Use \(names.describeTools) for signatures."
        }
        return nil
    }

    // MARK: inspect_run

    func inspect(_ record: CodeRunRecord) -> String {
        var lines = [Self.headline(record)]
        let timings = ["spawn", "load", "prelude", "check", "exec"].compactMap { key in record.timings[key].map { "\(key) \($0) ms" } }
        if !timings.isEmpty { lines.append("timings: " + timings.joined(separator: ", ")) }
        if !record.modules.isEmpty { lines.append("modules: " + record.modules.joined(separator: ", ")) }
        lines.append("--- script ---")
        lines.append(Self.numbered(record.source))
        if let detail = record.detail, !detail.isEmpty {
            lines.append("--- \(record.status == .typeError ? "type error" : "stopped because") ---")
            lines.append(record.status == .typeError || record.status == .error ? Self.annotate(detail, source: record.source) : detail)
        }
        if !record.answers.isEmpty || record.answersTruncated {
            lines.append("--- values ---"); lines.append(clip(record.answers, .max, truncated: record.answersTruncated))
        }
        if !record.stdout.isEmpty || record.stdoutTruncated {
            lines.append("--- stdout ---"); lines.append(clip(record.stdout, .max, truncated: record.stdoutTruncated))
        }
        for call in record.calls {
            var header = "--- call #\(call.number) \(call.name)"
            if let batch = call.batch { header += " (Portal.all batch \(batch))" }
            header += " at \(call.startMs) ms, \(call.durationMs.map { "\($0) ms" } ?? "unfinished") ---"
            lines.append(header)
            lines.append("args: " + Self.json(call.arguments, limit: 2048))
            if let error = call.error { lines.append("error: " + error) }
            if let result = call.result { lines.append("result: " + String(result.prefix(4096)) + (result.utf8.count > 4096 || call.truncated ? " … (see call \(call.number))" : "")) }
        }
        if record.droppedCalls > 0 { lines.append("… \(record.droppedCalls) more calls were not kept.") }
        return Self.fit(lines.joined(separator: "\n"))
    }

    func inspect(_ record: CodeRunRecord, call number: Int) -> String? {
        guard let call = record.calls.first(where: { $0.number == number }) else { return nil }
        var lines = ["run \(record.id) · call #\(call.number) \(call.name) · \(call.durationMs.map { "\($0) ms" } ?? "unfinished")"]
        lines.append("args: " + Self.json(call.arguments, limit: .max))
        if let error = call.error { lines.append("error: " + error) }
        if let result = call.result { lines.append("result:\n" + result + (call.truncated ? "\n… (the rest was not kept)" : "")) }
        return Self.fit(lines.joined(separator: "\n"))
    }

    // MARK: Providers, search_tools and describe_tools

    /// The providers listed in `run_ocaml`'s description. Tool counts are left out so that a tool coming or going
    /// leaves the tool list, and the prompt cache over it, as it was.
    func providers(_ bindings: CodeModeBindings) -> String {
        guard !bindings.providers.isEmpty else { return "No tool providers are available to Code Mode." }
        let lines = bindings.providers.map { provider in
            let label = provider.name.isEmpty ? (provider.modules.first ?? "Unknown") : provider.name
            let modules = provider.modules.count == 1
                ? "module \(provider.modules[0])"
                : "modules \(provider.modules.joined(separator: ", "))"
            return "- \(label) (\(modules))"
        }
        let footer = "Use \(names.searchTools) to find their tools, or \(names.describeTools) with a module name."
        return (["Available providers:"] + lines + [footer]).joined(separator: "\n")
    }

    func search(_ results: [CodeModeBindings.Function], query: String, bindings: CodeModeBindings) -> String {
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            guard !bindings.modules.isEmpty else { return "No tools are available to Code Mode." }
            return (bindings.modules.map { module in
                let names = module.functions.map(\.name)
                return "\(module.name) (\(Self.plural(names.count, "tool"))): " + names.prefix(25).joined(separator: ", ") + (names.count > 25 ? ", …" : "")
            } + ["Use \(names.describeTools) for signatures and result types."]).joined(separator: "\n")
        }
        guard !results.isEmpty else {
            return "No tools match \"\(query)\". Search with other words, or describe a module from the providers "
                + "\(names.runOCaml) lists."
        }
        return (results.map { function in
            "\(function.path) (\(function.tool.name)) — " + Self.oneLine(function.tool.description, 120)
        } + ["Use \(names.describeTools) for signatures and result types."]).joined(separator: "\n")
    }

    func describe(_ functions: [CodeModeBindings.Function], missing: [String]) -> String {
        var blocks: [String] = []
        let grouped = Dictionary(grouping: functions, by: \.module).sorted { $0.key < $1.key }
        for (module, members) in grouped {
            var lines = ["module \(module) : sig"]
            for function in members {
                if let result = function.result { lines += result.describe(indent: "  ") }
                lines.append("  val \(function.name) : \(function.signature)")
                var doc = ["  (** " + Self.oneLine(function.tool.description, 1200) + " [\(function.tool.name)]"]
                for parameter in function.parameters {
                    var text = "      \(parameter.required ? "~" : "?")\(parameter.label)"
                    if parameter.label != parameter.key { text += " (\(parameter.key))" }
                    if let description = parameter.description { text += ": " + Self.oneLine(description, 300) }
                    if !parameter.choices.isEmpty { text += " " + Self.choices(parameter.choices) }
                    if let shape = parameter.shape { text += " JSON: " + Self.oneLine(shape, 600) }
                    doc.append(text)
                }
                if let result = function.result {
                    doc.append("      \(result.decoder) decodes this tool's JSON, as Portal.all returns it.")
                } else if let returns = function.returns {
                    doc.append("      Returns JSON: " + Self.oneLine(returns, 800))
                }
                if !function.tool.isReadOnly { doc.append("      May change data.") }
                doc[doc.count - 1] += " *)"
                lines += doc
            }
            lines.append("end")
            blocks.append(lines.joined(separator: "\n"))
        }
        if !missing.isEmpty { blocks.append("Not found: " + missing.joined(separator: ", ") + ". Use \(names.searchTools) to find tools.") }
        return Self.fit(blocks.joined(separator: "\n\n"))
    }

    // MARK: Helpers

    /// `One of: "open", "closed".`, listing at most 30.
    static func choices(_ values: [String]) -> String {
        "One of: " + values.prefix(30).map { "\"\($0)\"" }.joined(separator: ", ") + (values.count > 30 ? ", …" : "") + "."
    }

    static func plural(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }

    func clip(_ text: String, _ limit: Int, truncated: Bool) -> String {
        var body = text.hasSuffix("\n") ? String(text.dropLast()) : text
        var cut = truncated
        if body.utf8.count > limit { body = String(body.utf8.prefix(limit)) ?? String(body.prefix(limit / 4)); cut = true }
        return cut ? body + "\n… (truncated; see \(names.inspectRun))" : body
    }

    static func oneLine(_ text: String, _ limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }

    static func json(_ value: JSONValue, limit: Int) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return text.utf8.count > limit ? (String(text.utf8.prefix(limit)) ?? "") + "…" : text
    }

    private static func numbered(_ source: String) -> String {
        source.components(separatedBy: "\n").enumerated().map { String(format: "%3d | ", $0.offset + 1) + $0.element }.joined(separator: "\n")
    }

    /// Keeps a reply under the size every client accepts.
    private static func fit(_ text: String) -> String {
        guard text.utf8.count > inspectBytes else { return text }
        return (String(text.utf8.prefix(inspectBytes)) ?? String(text.prefix(inspectBytes / 4))) + "\n… (cut at 200 KB; ask for one call with call)"
    }
}
