import Foundation
import SwiftAgent

/// The definitions of Code Mode's four tools. `run_ocaml`'s description names the providers scripts can reach, so
/// the agent knows them without a call; the definitions change only when those providers or their modules do, not when
/// single tools come and go.
struct CodeModeTools {
    let names: CodeModeToolNames
    let limits: CodeModeLimits

    /// `scriptsChangeNothing` marks `run_ocaml` read-only, so it may run beside other read-only calls, when every
    /// tool its scripts can call is read-only.
    func definitions(_ bindings: CodeModeBindings, scriptsChangeNothing: Bool) -> [AgentToolDefinition] {
        CodeModeMetaTool.allCases.map { tool in
            var text = description(tool)
            if tool == .runOCaml {
                text += "\n\n" + CodeModeReport(names: names).providers(bindings)
            }
            return AgentToolDefinition(
                name: names.name(of: tool),
                description: text,
                parameters: schema(tool),
                isReadOnly: tool != .runOCaml || scriptsChangeNothing
            )
        }
    }

    // MARK: - Descriptions

    func description(_ tool: CodeModeMetaTool) -> String {
        switch tool {
        case .searchTools:
            return """
            Find the tools you can call from \(names.runOCaml). Code Mode is on: instead of listing every tool, it names \
            the available providers in \(names.runOCaml)'s description, lets you search for tools here, and call them \
            from an OCaml script. Returns matching functions as Module.function with the tool each one calls. An empty \
            query lists every module.
            """
        case .describeTools:
            return """
            Show the OCaml signatures of tools, with their parameter docs and the record types they return, before \
            calling them from \(names.runOCaml). Accepts Module.function names, qualified tool names such as \
            github__search_issues, or a module name for all of its functions.
            """
        case .runOCaml:
            return """
            Run an OCaml script that calls tools and get back what it printed. Use it to chain tool calls, filter or \
            join their results, and return only what you need.

            Load skills whose descriptions match the task. Tool names in those skills can refer to functions here even \
            when absent from your direct tool list. Describe qualified names with \(names.describeTools), or look up \
            bare names with \(names.searchTools).

            The whole script is type-checked before it runs: if it does not compile, no tool is called and you get the \
            compiler error. Look up signatures with \(names.describeTools) first.

            - Tools are functions in generated modules, one per source: Github.search_issues ~query:"crash" ~limit:5 (). \
            Required parameters are labelled (~query), optional ones are ?-labelled, and every call ends with ().
            - For a required option parameter, pass ~filter:None for JSON null or ~filter:(Some value) for a value.
            - A tool whose signature returns a record type gives you that OCaml record: read its fields directly \
            (issue.title, List.map (fun l -> l.name) issue.labels). Optional fields are options. int is 32-bit here, so \
            integers are float unless their range fits.
            - Other tools return Yojson.Safe.t. Read them with Yojson.Safe.Util: open Yojson.Safe.Util, then member \
            "items" r |> to_list, to_string, to_int, to_string_option.
            - Portal.all [(name, args); ...] calls tools concurrently by qualified name, for example Portal.all \
            [("github__get_issue", `Assoc [("number", `Int 12)])]. It returns JSON: turn it into records with the \
            decoder \(names.describeTools) names, such as List.map Github.get_issue_result_of_yojson. Portal.try_call \
            and Portal.all_results return result values instead of raising.
            - A failed tool raises Portal.Tool_error message; catch it with try ... with Portal.Tool_error e -> ...
            - Print the answer with print_endline or Printf.printf. Top-level let bindings are also shown with their \
            types and values.
            - Only Stdlib, Yojson and Portal are available: no files, network or processes.
            - Tool calls made before a failure have taken effect. Check \(names.inspectRun) before running a script \
            that changes data again.
            """
        case .inspectRun:
            return """
            Show a Code Mode run in full: its script, the values of its top-level bindings, everything it printed, and \
            every tool call it made with arguments, result and timing. Use run_id "last" for your latest run, and call \
            to see one call's complete result.
            """
        }
    }

    // MARK: - Schemas

    func schema(_ tool: CodeModeMetaTool) -> JSONValue {
        switch tool {
        case .searchTools:
            return Self.object([
                "query": Self.property("string", "Words to look for in tool names and descriptions. Empty lists the modules."),
                "limit": Self.property(
                    "integer",
                    "At most this many results; 10 by default.",
                    ["minimum": .int(1), "maximum": .int(30)]
                ),
            ], required: ["query"])
        case .describeTools:
            return Self.object([
                "names": Self.property(
                    "array",
                    "Module.function names, qualified tool names or module names.",
                    ["items": .object(["type": .string("string")]), "minItems": .int(1), "maxItems": .int(20)]
                ),
            ], required: ["names"])
        case .runOCaml:
            let seconds = Int(limits.defaultSeconds)
            return Self.object([
                "code": Self.property("string", "The OCaml script."),
                "timeout_seconds": Self.property(
                    "integer",
                    "Stop the script after this long; \(seconds) by default.",
                    ["minimum": .int(1), "maximum": .int(Int(limits.maxSeconds))]
                ),
            ], required: ["code"])
        case .inspectRun:
            return Self.object([
                "run_id": Self.property("string", "The run's id from \(names.runOCaml), or \"last\"."),
                "call": Self.property(
                    "integer",
                    "Show only this call, by its number, with its complete result.",
                    ["minimum": .int(1)]
                ),
                "format": Self.property(
                    "string",
                    "text (default) or json.",
                    ["enum": .array([.string("text"), .string("json")])]
                ),
            ], required: ["run_id"])
        }
    }

    private static func object(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array(required.map { .string($0) }),
            "additionalProperties": .bool(false),
        ])
    }

    private static func property(_ type: String, _ description: String, _ extra: [String: JSONValue] = [:]) -> JSONValue {
        .object(["type": .string(type), "description": .string(description)].merging(extra) { first, _ in first })
    }
}
