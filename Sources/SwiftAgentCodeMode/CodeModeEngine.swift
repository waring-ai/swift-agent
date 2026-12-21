import Foundation
import SwiftAgent

/// One agent's Code Mode: its configuration, the scripts it is running and the runs it has made.
///
/// Give each agent its own engine, through `CodeModeToolProvider`, so each has its own settings and sees only its own
/// runs. The provider asks the engine for the agent's tools every round, so a change made with `configure(_:)` takes
/// effect on the agent's next step.
public actor CodeModeEngine {
    // MARK: - Properties

    public private(set) var configuration: CodeModeConfiguration
    /// What runs the scripts; nil when no runner was found, in which case Code Mode stays off.
    public nonisolated let runner: (any CodeScriptRunner)?
    private var store = CodeRunStore()
    private var cached: (key: Data, bindings: CodeModeBindings)?
    private var activeRuns = 0
    private var executions: [UUID: CodeRunExecution] = [:]

    // MARK: - Init

    /// `runner` defaults to the `swift-agent-ocaml` runner built with this package, on macOS.
    public init(
        configuration: CodeModeConfiguration = CodeModeConfiguration(),
        runner: (any CodeScriptRunner)? = CodeModeEngine.bundledRunner()
    ) {
        self.configuration = configuration
        self.runner = runner
        store.maxRuns = configuration.limits.keptRuns
    }

    /// The runner built with this package, when it can be found; nil on platforms that can't start processes.
    public static func bundledRunner() -> (any CodeScriptRunner)? {
        #if os(macOS)
        return ProcessCodeRunner.bundled()
        #else
        return nil
        #endif
    }

    // MARK: - Configuration

    /// Whether the agent is offered Code Mode's tools.
    public var isActive: Bool {
        configuration.exposure != .off && runner != nil
    }

    public func configure(_ configuration: CodeModeConfiguration) {
        self.configuration = configuration
        store.maxRuns = configuration.limits.keptRuns
    }

    public func update(_ change: @Sendable (inout CodeModeConfiguration) -> Void) {
        var next = configuration
        change(&next)
        configure(next)
    }

    // MARK: - Runs

    /// The agent's kept runs, newest first.
    public var runs: [CodeRunRecord] { store.records }

    /// A kept run by id, or the latest for `last`.
    public func run(id: String) -> CodeRunRecord? {
        store.record(id)
    }

    /// Stops every script the agent is running.
    public func stopAll() {
        for execution in executions.values {
            execution.stop(.cancelled, "Code Mode was stopped.")
        }
    }

    // MARK: - Serving the provider

    /// The tools the agent is offered, given the tools its provider has.
    func tools(offering base: [AgentToolDefinition]) -> [AgentToolDefinition] {
        guard isActive else {
            return base
        }
        let reserved = Set(configuration.names.all)
        let scriptable = scriptableTools(base)
        let scriptableNames = Set(scriptable.map(\.name))
        let meta = CodeModeTools(names: configuration.names, limits: configuration.limits)
            .definitions(bindings(for: scriptable), scriptsChangeNothing: scriptable.allSatisfy(\.isReadOnly))
        let direct: [AgentToolDefinition]
        switch configuration.exposure {
        case .off, .alongside:
            direct = base
        case .replacing(let except):
            direct = base.filter { !scriptableNames.contains($0.name) || except.contains($0.name) }
        }
        return direct.filter { !reserved.contains($0.name) } + meta
    }

    /// The skills Code Mode adds to the agent's.
    func skills() -> [AgentSkill] {
        guard isActive, configuration.offersSkill else {
            return []
        }
        return [CodeModeSkill.skill(configuration.names)]
    }

    /// Whether `name` is one of Code Mode's tools while the agent is offered them.
    func handles(_ name: String) -> Bool {
        isActive && configuration.names.tool(named: name) != nil
    }

    /// Answers a call to one of Code Mode's tools, or returns nil for any other name. `base` is the tools the agent's
    /// provider has, and `invoke` calls one of them.
    func handle(
        _ name: String,
        arguments: JSONValue,
        base: [AgentToolDefinition],
        invoke: @escaping CodeModeInvoke
    ) async -> AgentToolResult? {
        guard isActive, let tool = configuration.names.tool(named: name) else {
            return nil
        }
        let report = CodeModeReport(names: configuration.names)
        switch tool {
        case .searchTools:
            let query = arguments["query"].string ?? ""
            let limit = min(30, max(1, arguments["limit"].integer ?? 10))
            let bindings = bindings(for: scriptableTools(base))
            return .text(report.search(bindings.search(query, limit: limit), query: query, bindings: bindings))
        case .describeTools:
            return describe(arguments, base: base, report: report)
        case .runOCaml:
            return await runScript(arguments, base: base, invoke: invoke, report: report)
        case .inspectRun:
            return inspect(arguments, report: report)
        }
    }

    // MARK: - Tools

    private func describe(_ arguments: JSONValue, base: [AgentToolDefinition], report: CodeModeReport) -> AgentToolResult {
        let requested = arguments["names"].array?.compactMap(\.string) ?? arguments["names"].string.map { [$0] } ?? []
        guard !requested.isEmpty else {
            return Self.failure("Name at least one tool or module to describe.")
        }
        let bindings = bindings(for: scriptableTools(base))
        var found: [CodeModeBindings.Function] = []
        var missing: [String] = []
        for name in requested.prefix(20) {
            if let function = bindings.function(named: name) {
                found.append(function)
            } else if let module = bindings.module(named: name) {
                found += bindings.functions(inModule: module)
            } else {
                missing.append(name)
            }
        }
        var seen = Set<String>()
        found = found.filter { seen.insert($0.tool.name).inserted }
        let text = report.describe(found, missing: missing)
        return found.isEmpty ? Self.failure(text) : .text(text)
    }

    private func inspect(_ arguments: JSONValue, report: CodeModeReport) -> AgentToolResult {
        guard let id = arguments["run_id"].string, let record = store.record(id) else {
            return Self.failure("No such run. Runs are kept for a while; use \"last\" for your latest.")
        }
        if arguments["format"].string == "json" {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = .sortedKeys
            let json = (try? encoder.encode(record)).map { String(decoding: $0, as: UTF8.self) }
            return .text(json ?? "{}")
        }
        if let number = arguments["call"].integer {
            guard let text = report.inspect(record, call: number) else {
                return Self.failure("Run \(record.id) has no call #\(number).")
            }
            return .text(text)
        }
        return .text(report.inspect(record))
    }

    private func runScript(
        _ arguments: JSONValue,
        base: [AgentToolDefinition],
        invoke: @escaping CodeModeInvoke,
        report: CodeModeReport
    ) async -> AgentToolResult {
        let limits = configuration.limits
        guard let source = arguments["code"].string,
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return Self.failure("Pass the OCaml script as code.")
        }
        guard source.utf8.count <= limits.scriptBytes else {
            return Self.failure("Scripts must be under \(limits.scriptBytes / 1024) KB.")
        }
        guard let runner else {
            return Self.failure("Code Mode has no runner to run scripts with.")
        }
        guard activeRuns < limits.concurrentRuns else {
            return Self.failure("Too many Code Mode runs are in progress. Wait for one to finish.")
        }
        activeRuns += 1
        let key = UUID()
        defer {
            activeRuns -= 1
            executions[key] = nil
        }
        let scriptable = scriptableTools(base)
        let bindings = bindings(for: scriptable)
        let prelude = bindings.prelude(for: source)
        let requested = arguments["timeout_seconds"].number ?? limits.defaultSeconds
        let execution = CodeRunExecution(
            record: CodeRunRecord(id: store.newID(), source: source, modules: prelude.modules),
            prelude: prelude.text,
            allowed: Set(scriptable.map(\.name)),
            invoke: invoke,
            names: configuration.names,
            seconds: min(limits.maxSeconds, max(1, requested)),
            limits: limits,
            runner: runner
        )
        executions[key] = execution
        let finished = await execution.run()
        store.save(finished)
        let summary = report.summary(finished, bindings: bindings)
        // Failures start with ERROR, as swift-agent tool results do, so hosts and views read them as failed calls.
        let text = finished.status == .ok ? summary : "ERROR: " + summary
        return AgentToolResult(parts: [.text(text)] + execution.media)
    }

    // MARK: - Helpers

    private func scriptableTools(_ base: [AgentToolDefinition]) -> [AgentToolDefinition] {
        let reserved = Set(configuration.names.all).union([AgentSkill.loadToolName])
        return base.filter { !reserved.contains($0.name) && configuration.scriptable.includes($0) }
    }

    private func bindings(for tools: [AgentToolDefinition]) -> CodeModeBindings {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let key = (try? encoder.encode(tools)) ?? Data()
        let module = Data(configuration.defaultModule.utf8)
        if let cached, cached.key == key + module {
            return cached.bindings
        }
        let bindings = CodeModeBindings(tools: tools, defaultModule: configuration.defaultModule)
        cached = (key + module, bindings)
        return bindings
    }

    private static func failure(_ message: String) -> AgentToolResult {
        .text("ERROR: " + message)
    }
}
