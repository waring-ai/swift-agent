import Foundation
import SwiftAgent
import Testing
@testable import SwiftAgentCodeMode

@Suite struct CodeModeBindingsTests {
    private let report = CodeModeReport(names: CodeModeToolNames())

    @Test func generatesLabelledSignatures() throws {
        let state: JSONValue = .object([
            "type": .array([.string("string"), .string("null")]),
            "enum": .array([.string("open"), .null]),
        ])
        let labels: JSONValue = .object(["type": .string("array"), "items": stringSchema])
        let bindings = CodeModeBindings(tools: [
            tool(
                "github__search_issues",
                ["query": stringSchema, "limit": integerSchema, "labels": labels, "state": state],
                required: ["query", "state"]
            ),
        ])
        let function = try #require(bindings.function(named: "Github.search_issues"))
        let signature = "?labels:string list -> ?limit:int -> query:string -> state:string option -> unit -> Yojson.Safe.t"
        #expect(function.signature == signature)
        #expect(function.definition.hasPrefix("let search_issues ?labels ?limit ~query ~state () = "))
        let nullable = #"(match state with None -> A_.json "state" `Null | Some value -> A_.str "state" value)"#
        #expect(function.definition.contains(nullable))
        #expect(report.describe([function], missing: []).contains("val search_issues : " + signature))
        #expect(bindings.function(named: "github__search_issues")?.path == "Github.search_issues")
        #expect(function.parameters.first { $0.key == "state" }?.choices == ["open"])
    }

    @Test func respectsNullConstraintsAndKeepsComplexArgumentsAsJSON() throws {
        let state: JSONValue = .object([
            "type": .array([.string("string"), .string("null")]),
            "enum": .array([.string("open")]),
        ])
        let filter: JSONValue = .object(["type": .array([.string("object"), .string("null")])])
        let bindings = CodeModeBindings(tools: [
            tool("github__search_issues", ["filter": filter, "state": state], required: ["filter", "state"]),
        ])
        let function = try #require(bindings.function(named: "Github.search_issues"))
        #expect(function.signature == "filter:Yojson.Safe.t -> state:string -> unit -> Yojson.Safe.t")
        #expect(function.definition.contains(#"[A_.json "filter" filter; A_.str "state" state]"#))
    }

    @Test func sanitizesNamesAndKeepsReservedModulesFree() throws {
        let bindings = CodeModeBindings(tools: [
            tool("list__to", ["to": stringSchema, "from": stringSchema, "end": integerSchema], required: ["to"]),
            tool("kando-sentry__get-issue", [:]),
            tool("portal__ping", [:]),
            tool("9lives__Run", [:]),
        ])
        #expect(bindings.modules.map(\.name) == ["Kando_sentry", "List_tools", "M_9lives", "Portal_tools"])
        let to = try #require(bindings.function(named: "list__to"))
        #expect(to.name == "to_")
        #expect(to.parameters.map(\.label) == ["end_", "from", "to_"])
        #expect(to.definition.contains(#"A_.str "to" to_"#))
        #expect(bindings.function(named: "kando-sentry__get-issue")?.name == "get_issue")
        #expect(bindings.function(named: "9lives__Run")?.name == "run")
        #expect(CodeModeBindings.literal("a\"b\\c\n") == #""a\"b\\c\n""#)
    }

    @Test func groupsUnqualifiedToolsBySourceOrTheDefaultModule() {
        let bindings = CodeModeBindings(
            tools: [
                tool("read_file", ["path": stringSchema], required: ["path"]),
                tool("list_events", [:], source: "Calendar"),
            ],
            defaultModule: "Workspace"
        )
        #expect(bindings.modules.map(\.name) == ["Calendar", "Workspace"])
        #expect(bindings.function(named: "read_file")?.path == "Workspace.read_file")
        #expect(bindings.function(named: "read_file")?.definition.contains(#"Portal.call "read_file""#) == true)
        #expect(bindings.providers == [
            CodeModeBindings.Provider(name: "Calendar", modules: ["Calendar"]),
            CodeModeBindings.Provider(name: "Workspace", modules: ["Workspace"]),
        ])
    }

    @Test func preludeHoldsOnlyWhatTheScriptNames() {
        let bindings = CodeModeBindings(tools: [
            tool("github__search_issues", ["query": stringSchema], required: ["query"]),
            tool("github__get_issue", ["number": integerSchema], required: ["number"]),
            tool("jira__find", ["query": stringSchema], required: ["query"]),
            tool("slack__post", ["text": stringSchema], required: ["text"]),
        ])
        let one = bindings.prelude(for: #"let x = Github.search_issues ~query:"a" () (* Jira is not called *)"#)
        #expect(one.modules == ["Github", "Jira"])
        #expect(one.text.contains("search_issues") && !one.text.contains("get_issue") && !one.text.contains("slack"))
        // A bare mention (here in a comment) could be `open Jira`, so the whole module comes along.
        #expect(one.text.contains("let find"))
        let opened = bindings.prelude(for: "open Github\nlet x = get_issue ~number:1 ()")
        #expect(opened.text.contains("get_issue") && opened.text.contains("search_issues"))
        #expect(bindings.prelude(for: "let () = print_endline \"hi\"").modules.isEmpty)
    }

    @Test func searchPrefersNamesAndWholeMatches() {
        let bindings = CodeModeBindings(tools: [
            tool("github__search_issues", [:], description: "Search issues and pull requests"),
            tool("github__get_issue", [:], description: "Read one issue"),
            tool("jira__find", [:], description: "Find tickets"),
        ])
        #expect(bindings.search("search issue", limit: 10).map(\.path) == ["Github.search_issues", "Github.get_issue"])
        #expect(bindings.search("tickets", limit: 10).map(\.path) == ["Jira.find"])
        #expect(bindings.search("", limit: 10).isEmpty)
    }

    @Test func reportsPointAtTheError() {
        let source = "let a = 1\nlet c = Github.search_issues ~query:\"x\" ~limit:\"5\" ()"
        let annotated = CodeModeReport.annotate(
            "Line 2, characters 47-50:\nError: This constant has type string",
            source: source
        )
        let lines = annotated.components(separatedBy: "\n")
        #expect(lines[1] == "2 | let c = Github.search_issues ~query:\"x\" ~limit:\"5\" ()")
        #expect(lines[2] == String(repeating: " ", count: 51) + "^^^")
        let bindings = CodeModeBindings(tools: [tool("github__search_issues", [:])])
        #expect(report.hint("Error: Unbound module Gitlab", bindings: bindings) == "Tool modules: Github.")
        #expect(report.hint("Error: Unbound module GitHub", bindings: bindings) == "Did you mean Github?")
        let suggestion = report.hint("Error: Unbound value Github.serch", bindings: bindings)
        #expect(suggestion?.hasPrefix("Github has: search_issues.") == true)
    }

    @Test func describeShowsModuleSignatures() {
        let number: JSONValue = .object(["type": .string("integer"), "description": .string("Issue number")])
        let bindings = CodeModeBindings(tools: [
            tool("github__get_issue", ["number": number], required: ["number"], description: "Read one issue",
                 isReadOnly: true),
        ])
        let text = report.describe(bindings.functions, missing: ["Nope.x"])
        #expect(text.contains("module Github : sig\n  val get_issue : number:int -> unit -> Yojson.Safe.t"))
        #expect(text.contains("~number: Issue number"))
        #expect(!text.contains("May change data."))
        #expect(text.contains("Not found: Nope.x. Use search_tools to find tools."))
    }

    @Test func listsProvidersWithoutIndividualTools() {
        let bindings = CodeModeBindings(tools: [
            tool("github__search_issues", [:], source: "GitHub"),
            tool("github__get_issue", [:], source: "GitHub"),
            tool("kando-sentry__get_ticket", [:], source: "Kando Sentry"),
            tool("list__to", [:], source: "List"),
        ])
        #expect(bindings.providers == [
            CodeModeBindings.Provider(name: "GitHub", modules: ["Github"]),
            CodeModeBindings.Provider(name: "Kando Sentry", modules: ["Kando_sentry"]),
            CodeModeBindings.Provider(name: "List", modules: ["List_tools"]),
        ])
        let text = report.providers(bindings)
        #expect(text.contains("- GitHub (module Github)"))
        #expect(text.contains("- Kando Sentry (module Kando_sentry)"))
        #expect(text.contains("- List (module List_tools)"))
        for name in ["search_issues", "get_issue", "get_ticket", "to_"] {
            #expect(!text.contains(name))
        }
        #expect(report.providers(CodeModeBindings(tools: [])) == "No tool providers are available to Code Mode.")
    }

    @Test func namesCarryTheHostsPrefix() {
        let names = CodeModeToolNames(prefix: "portal__")
        #expect(names.all == ["portal__search_tools", "portal__describe_tools", "portal__run_ocaml", "portal__inspect_run"])
        #expect(names.tool(named: "portal__run_ocaml") == .runOCaml)
        #expect(names.tool(named: "run_ocaml") == nil)
        let text = CodeModeReport(names: names).providers(CodeModeBindings(tools: [tool("github__x", [:])]))
        #expect(text.hasSuffix("Use portal__search_tools to find their tools, or portal__describe_tools with a module name."))
    }
}

@Suite struct CodeRunStoreTests {
    @Test func keepsTheNewestRuns() {
        var store = CodeRunStore()
        store.maxRuns = 2
        let ids = (0..<3).map { _ in store.newID() }
        for id in ids {
            store.save(CodeRunRecord(id: id, source: "x", modules: []))
        }
        #expect(store.record(ids[0]) == nil)
        #expect(store.record(ids[2])?.id == ids[2])
        #expect(store.record("last")?.id == ids[2])
        #expect(store.records.map(\.id) == [ids[2], ids[1]])
    }

    @Test func dropsOldRunsPastTheByteBudget() {
        var store = CodeRunStore()
        store.maxBytes = 100
        store.save(CodeRunRecord(id: "r-1", source: String(repeating: "a", count: 80), modules: []))
        store.save(CodeRunRecord(id: "r-2", source: String(repeating: "b", count: 80), modules: []))
        #expect(store.record("r-1") == nil)
        #expect(store.record("r-2") != nil)
    }
}
