import Foundation
import SwiftAgent
import Testing
@testable import SwiftAgentCodeMode

/// Scripts run by the `swift-agent-ocaml` runner built beside the tests.
@Suite(.serialized, .enabled(if: codeRuntime != nil, "Build swift-agent-ocaml to run scripts"))
struct CodeModeRunTests {
    @Test func chainsCallsAndReportsValues() async throws {
        let harness = CodeModeHarness()
        let result = try await harness.run("""
            open Yojson.Safe.Util
            let issues = Github.search_issues ~query:"crash" ~limit:5 () |> member "items" |> to_list
            let numbers = List.map (fun i -> i |> member "number" |> to_int) issues
            let states = Portal.all (List.map (fun n -> ("github__get_issue", `Assoc ["number", `Int n])) numbers)
              |> List.map (fun s -> s |> member "number" |> to_int)
            let () = Printf.printf "%d issues\n" (List.length issues)
            """)
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.hasPrefix("run r-") && result.text.contains(" · ok · ") && result.text.contains("3 tool calls"))
        #expect(result.text.contains("--- stdout ---\n2 issues"))
        #expect(result.text.contains("val numbers : int list = [12; 15]"))
        #expect(result.text.contains("val states : int list = [12; 15]"))
        #expect(result.text.contains("#2-3 Portal.all [github__get_issue ×2]"))
        #expect(result.text.contains(#"Details: inspect_run {"run_id":""#))
        let record = try await harness.lastRun()
        #expect(record.status == .ok)
        #expect(record.calls.map(\.name) == ["github__search_issues", "github__get_issue", "github__get_issue"])
        #expect(record.calls.map(\.batch) == [nil, 1, 1])
        #expect(record.modules == ["Github"])
        #expect(record.calls[0].arguments == .object(["query": .string("crash"), "limit": .int(5)]))
    }

    @Test func returnsNestedToolMediaWithTheRunSummary() async throws {
        let harness = CodeModeHarness()
        let result = try await harness.call(.runOCaml, ["code": .string("let _ = Github.picture ()")])
        #expect(!result.text.hasPrefix("ERROR"), "\(result.text)")
        #expect(result.attachments == [.data(Data([1, 2, 3]), mimeType: "image/png")])
    }

    @Test func typeErrorsCallNoTools() async throws {
        let harness = CodeModeHarness()
        let result = try await harness.run("""
            let a = Github.search_issues ~query:"crash" ()
            let b = Github.search_issues ~query:"x" ~limit:"5" ()
            """)
        #expect(result.isError)
        #expect(result.text.contains("type error · no tools were called"))
        #expect(result.text.contains("2 | let b = Github.search_issues"))
        #expect(result.text.contains("^^^"))
        #expect(harness.invoked.isEmpty)
        let unknown = try await harness.run("let x = Gitlab.list ()")
        #expect(unknown.text.contains("Tool modules: Github, Jira."))
    }

    @Test func requiredNullableArgumentsReachTheToolAsNullOrAValue() async throws {
        let harness = CodeModeHarness()
        harness.tools.define([
            tool("jira__find", ["filter": nullableStringSchema, "query": nullableStringSchema], required: ["filter"],
                 source: "Jira"),
        ])
        let omitted = try await harness.run("let result : Yojson.Safe.t = Jira.find ()")
        #expect(omitted.isError)
        #expect(omitted.text.contains("type error · no tools were called"))
        #expect(harness.invoked.isEmpty)

        let supplied = try await harness.run("""
            let without_filter = Jira.find ~filter:None ()
            let with_filter = Jira.find ~filter:(Some "open") ~query:"crash" ()
            """)
        #expect(!supplied.isError, "\(supplied.text)")
        let record = try await harness.lastRun()
        #expect(record.calls.map(\.arguments) == [
            .object(["filter": .null]),
            .object(["filter": .string("open"), "query": .string("crash")]),
        ])
    }

    @Test func failuresPartwayKeepTheCallsMade() async throws {
        let harness = CodeModeHarness()
        let result = try await harness.run("""
            let found = Github.search_issues ~query:"crash" ()
            let closed = Github.close_issue ~number:12 ()
            """)
        #expect(result.isError)
        #expect(result.text.contains("uncaught exception"))
        #expect(result.text.contains("2 tool calls (1 failed) made before it stopped"))
        #expect(result.text.contains(#"Exception: Portal.Tool_error "Permission denied"."#))
        #expect(harness.invoked == ["search_issues", "close_issue"])
        let caught = try await harness.run("""
            let outcome = match Portal.try_call "github__close_issue" (`Assoc ["number", `Int 1]) with Ok _ -> "ok" | Error e -> e
            """)
        #expect(!caught.isError)
        #expect(caught.text.contains(#"val outcome : string = "Permission denied""#))
    }

    @Test func runawayScriptsAreKilledAtTheirDeadline() async throws {
        let harness = CodeModeHarness()
        let start = Date()
        let result = try await harness.run("let rec spin n = spin (n + 1)\nlet () = spin 0", timeout: 2)
        #expect(Date().timeIntervalSince(start) < 6)
        #expect(result.isError)
        #expect(result.text.contains("timed out"))
        #expect(try await harness.lastRun().status == .timeout)
    }

    @Test func aDeadlineAbandonsAToolCallInFlight() async throws {
        let harness = CodeModeHarness()
        let start = Date()
        let result = try await harness.run("let x = Github.slow ()", timeout: 2)
        #expect(Date().timeIntervalSince(start) < 6)
        #expect(result.text.contains("timed out"))
        let record = try await harness.lastRun()
        #expect(record.calls.first?.ok == false)
    }

    @Test func cancellingTheTurnKillsTheRun() async throws {
        let harness = CodeModeHarness()
        let task = Task { try await harness.run("let x = Github.slow ()") }
        let deadline = Date().addingTimeInterval(10)
        while harness.invoked.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(harness.invoked == ["slow"])
        task.cancel()
        _ = try? await task.value
        let record = try await harness.lastRun()
        #expect(record.status == .cancelled)
        #expect(record.calls.first?.ok == false)
    }

    @Test func concurrentRunsAreLimitedPerAgent() async throws {
        var configuration = CodeModeConfiguration()
        configuration.limits.concurrentRuns = 1
        let harness = CodeModeHarness(configuration: configuration)
        let first = Task { try await harness.run("let x = Github.slow ()") }
        let deadline = Date().addingTimeInterval(10)
        while harness.invoked.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let second = try await harness.run("let () = print_endline \"hi\"")
        #expect(second.isError && second.text.contains("Too many Code Mode runs"))
        // Another agent has its own limit.
        let other = CodeModeHarness(configuration: configuration)
        let elsewhere = try await other.run("let () = print_endline \"hi\"")
        #expect(!elsewhere.isError, "\(elsewhere.text)")
        first.cancel()
        _ = try? await first.value
    }

    @Test func theFilterLimitsWhatScriptsReach() async throws {
        let harness = CodeModeHarness(configuration: CodeModeConfiguration(scriptable: .sources(["github"])))
        let typed = try await harness.run(#"let x = Jira.find ~query:"a" ()"#)
        #expect(typed.text.contains("type error"))
        #expect(typed.text.contains("Tool modules: Github."))
        let raw = try await harness.run(#"let x = Portal.try_call "jira__find" (`Assoc ["query", `String "a"])"#)
        #expect(raw.text.contains("jira__find is not an available tool"))
        let meta = try await harness.run(#"let x = Portal.try_call "run_ocaml" (`Assoc ["code", `String "1"])"#)
        #expect(meta.text.contains("run_ocaml is not an available tool"))
        #expect(harness.invoked.isEmpty)

        let none = CodeModeHarness(configuration: CodeModeConfiguration(exposure: .alongside, scriptable: .none))
        let pure = try await none.run("let x = 2 + 2")
        #expect(!pure.isError && pure.text.contains("val x : int = 4"))
        let blocked = try await none.run(#"let x = Github.search_issues ~query:"a" ()"#)
        #expect(blocked.isError && blocked.text.contains("No tools are available to Code Mode."))
        #expect(none.invoked.isEmpty)
    }

    @Test func runsAreKeptPerAgent() async throws {
        let first = CodeModeHarness()
        let second = CodeModeHarness()
        _ = try await first.run(#"let found = Github.search_issues ~query:"crash" ()"#)
        #expect(await first.provider.engine.runs.count == 1)
        #expect(await second.provider.engine.runs.isEmpty)
        let elsewhere = try await second.call(.inspectRun, ["run_id": .string("last")])
        #expect(elsewhere.text.hasPrefix("ERROR"))
    }

    @Test func inspectShowsTheWholeRun() async throws {
        let harness = CodeModeHarness()
        _ = try await harness.run(#"let found = Github.search_issues ~query:"crash" ()"#)
        let report = try await harness.call(.inspectRun, ["run_id": .string("last")]).text
        #expect(report.contains("--- script ---\n  1 | let found = Github.search_issues"))
        #expect(report.contains("--- call #1 github__search_issues"))
        #expect(report.contains(#"args: {"query":"crash"}"#))
        let one = try await harness.call(.inspectRun, ["run_id": .string("last"), "call": .int(1)]).text
        #expect(one.contains("Crash in sync"))
    }

    @Test func typedResultsReadAsRecords() async throws {
        let harness = CodeModeHarness()
        let result = try await harness.run("""
            let repo = Github.get_repo ~name:"portal" ()
            let () = Printf.printf "%s by %s, id %.0f, %d stars, %s, %s\n" repo.name repo.owner.login repo.id repo.stars
              (String.concat "+" repo.topics) (Option.value repo.license ~default:"no license")
            let batch = Portal.all [("github__get_repo", `Assoc [])] |> List.map Github.get_repo_result_of_yojson
            let kinds = List.map (fun r -> r.type_) batch
            """)
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.contains("--- stdout ---\nportal by jw, id 3000000000, 12 stars, swift+ocaml, no license"))
        #expect(result.text.contains(#"val kinds : string list = ["public"]"#))
        // A field the type doesn't have is a compile error, so no tool is called.
        let typo = try await harness.run("let t = (Github.get_repo ()).titel")
        #expect(typo.isError && typo.text.contains("type error · no tools were called"))
    }

    @Test func summaryKeepsFullOutput() async throws {
        let harness = CodeModeHarness()
        let result = try await harness.run(#"let () = print_string (String.make 40_000 'x')"#)
        #expect(result.text.contains(String(repeating: "x", count: 40_000)))
        #expect(!result.text.contains("truncated"))
    }
}
