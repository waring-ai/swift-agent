import Foundation
import SwiftAgent
import Testing
@testable import SwiftAgentCodeMode

/// What each agent is offered, by its own configuration. None of these run scripts.
@Suite struct CodeModeProviderTests {
    private let metaNames = ["search_tools", "describe_tools", "run_ocaml", "inspect_run"]

    @Test func replacingHidesScriptableToolsBehindTheMetaTools() async {
        let harness = CodeModeHarness(runner: UnusedCodeRunner())
        let names = await harness.provider.availableTools().map(\.name)
        #expect(names == metaNames)
        let skills = await harness.provider.availableSkills()
        #expect(skills.map(\.id) == ["code-mode"])
        #expect(skills.first?.instructions.contains("`run_ocaml`") == true)
    }

    @Test func replacingKeepsTheToolsItIsTold() async {
        let configuration = CodeModeConfiguration(exposure: .replacing(except: ["jira__find"]))
        let harness = CodeModeHarness(configuration: configuration, runner: UnusedCodeRunner())
        let names = await harness.provider.availableTools().map(\.name)
        #expect(names == ["jira__find"] + metaNames)
    }

    @Test func alongsideKeepsEveryDirectTool() async {
        let configuration = CodeModeConfiguration(exposure: .alongside)
        let harness = CodeModeHarness(configuration: configuration, runner: UnusedCodeRunner())
        let names = await harness.provider.availableTools().map(\.name)
        #expect(names.count == 7 + 4)
        #expect(names.suffix(4) == metaNames[...])
    }

    @Test func toolsScriptsCannotCallStayDirect() async throws {
        let configuration = CodeModeConfiguration(scriptable: .sources(["jira"]))
        let harness = CodeModeHarness(configuration: configuration, runner: UnusedCodeRunner())
        let tools = await harness.provider.availableTools()
        #expect(tools.map(\.name).filter { $0.hasPrefix("github__") }.count == 6)
        #expect(!tools.map(\.name).contains("jira__find"))
        let run = try #require(tools.first { $0.name == "run_ocaml" })
        #expect(run.description.contains("- Jira (module Jira)"))
        let providers = try #require(run.description.range(of: "Available providers:")).lowerBound
        #expect(!run.description[providers...].contains("Github"))
        // Every tool the scripts reach is read-only, so a run may go beside other read-only calls.
        #expect(run.isReadOnly)
    }

    @Test func runOCamlChangesDataWhenAScriptableToolDoes() async throws {
        let harness = CodeModeHarness(runner: UnusedCodeRunner())
        let run = try #require(await harness.provider.availableTools().first { $0.name == "run_ocaml" })
        #expect(!run.isReadOnly)
        #expect(run.description.contains("- github (module Github)\n- Jira (module Jira)"))
    }

    @Test func offIsTheBaseProvidersTools() async {
        let harness = CodeModeHarness(configuration: .off, runner: UnusedCodeRunner())
        #expect(await harness.provider.availableTools().count == 7)
        #expect(await harness.provider.availableSkills().isEmpty)
        let result = try? await harness.provider.executeResult(name: "run_ocaml", arguments: .object(["code": .string("1")]))
        #expect(result?.text == "ERROR: run_ocaml is not an available tool.")
    }

    @Test func withoutARunnerCodeModeStaysOff() async {
        let harness = CodeModeHarness(runner: nil)
        #expect(await harness.provider.engine.isActive == false)
        #expect(await harness.provider.availableTools().count == 7)
    }

    @Test func aChangedConfigurationAppliesToTheNextListing() async {
        let harness = CodeModeHarness(runner: UnusedCodeRunner())
        #expect(await harness.provider.availableTools().count == 4)
        await harness.provider.engine.configure(.off)
        #expect(await harness.provider.availableTools().count == 7)
        await harness.provider.engine.update { $0 = CodeModeConfiguration(names: CodeModeToolNames(prefix: "code__")) }
        let names = await harness.provider.availableTools().map(\.name)
        #expect(names == metaNames.map { "code__" + $0 })
    }

    @Test func eachAgentHasItsOwnSettings() async {
        let tools = FixtureTools()
        let base = StaticAgentToolProvider(systemPrompt: "Hi", tools: [tools])
        let scripted = CodeModeToolProvider(base: base, engine: CodeModeEngine(runner: UnusedCodeRunner()))
        let direct = CodeModeToolProvider(base: base, engine: CodeModeEngine(configuration: .off, runner: UnusedCodeRunner()))
        #expect(await scripted.availableTools().count == 4)
        #expect(await direct.availableTools().count == 7)
    }

    @Test func searchAndDescribeReachOnlyScriptableTools() async throws {
        let configuration = CodeModeConfiguration(scriptable: .named(["github__get_issue", "github__get_repo"]))
        let harness = CodeModeHarness(configuration: configuration, runner: UnusedCodeRunner())
        let search = try await harness.call(.searchTools, ["query": .string("issue")])
        #expect(search.text.contains("Github.get_issue (github__get_issue)"))
        #expect(!search.text.contains("search_issues"))
        let overview = try await harness.call(.searchTools, ["query": .string("")])
        #expect(overview.text.hasPrefix("Github (2 tools): get_issue, get_repo"))
        let describe = try await harness.call(.describeTools, ["names": .array([.string("Github.get_repo")])])
        #expect(describe.text.contains("  type get_repo_result = {\n    id : float;"))
        #expect(describe.text.contains("    type_ : string; (* \"type\" *)"))
        #expect(describe.text.contains(
            "and get_repo_owner = { login : string }\n  val get_repo : ?name:string -> unit -> get_repo_result"
        ))
        let hidden = try await harness.call(.describeTools, ["names": .array([.string("Jira")])])
        #expect(hidden.text.hasPrefix("ERROR"))
        let missing = try await harness.call(.inspectRun, ["run_id": .string("r-000000")])
        #expect(missing.text.hasPrefix("ERROR: No such run."))
    }
}
