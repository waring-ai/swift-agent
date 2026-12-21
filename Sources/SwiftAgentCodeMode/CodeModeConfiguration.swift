import Foundation
import SwiftAgent

/// How one agent uses Code Mode: whether its tools are offered directly, from OCaml scripts or both, which tools its
/// scripts may call, and the limits its runs keep to.
///
/// ```swift
/// var configuration = CodeModeConfiguration()
/// configuration.exposure = .replacing(except: ["read_file"])
/// configuration.scriptable = .sources(["github", "memory"])
/// configuration.limits.defaultSeconds = 30
/// ```
public struct CodeModeConfiguration: Sendable {
    /// Whether the agent gets Code Mode's tools, and what happens to the tools its scripts can call.
    public var exposure: CodeModeExposure
    /// The tools scripts may call. Tools left out stay direct tools whatever `exposure` says.
    public var scriptable: CodeModeToolFilter
    public var names: CodeModeToolNames
    public var limits: CodeModeLimits
    /// Whether the agent is offered the Code Mode skill, which teaches the workflow and the OCaml it needs.
    public var offersSkill: Bool
    /// The module for tools whose name has no `source__` prefix and whose definition names no `source`.
    public var defaultModule: String

    public init(
        exposure: CodeModeExposure = .replacing(),
        scriptable: CodeModeToolFilter = .all,
        names: CodeModeToolNames = CodeModeToolNames(),
        limits: CodeModeLimits = CodeModeLimits(),
        offersSkill: Bool = true,
        defaultModule: String = "Tools"
    ) {
        self.exposure = exposure
        self.scriptable = scriptable
        self.names = names
        self.limits = limits
        self.offersSkill = offersSkill
        self.defaultModule = defaultModule
    }

    /// Code Mode turned off: the agent sees its tools as it would without it.
    public static let off = CodeModeConfiguration(exposure: .off)
}

/// What an agent is offered once Code Mode is on.
public enum CodeModeExposure: Sendable, Equatable {
    /// No Code Mode tools; every tool is offered directly.
    case off
    /// Code Mode's tools in addition to every direct tool.
    case alongside
    /// Code Mode's tools in place of the tools scripts can call, except those named here, which stay direct as well.
    /// Tools scripts can't call stay direct.
    case replacing(except: Set<String> = [])
}

/// Which tools a script may call.
public enum CodeModeToolFilter: Sendable {
    case all
    case none
    /// Tools with these names.
    case named(Set<String>)
    /// Tools from these sources: the part of the name before `__` (`github` for `github__search_issues`), or the
    /// definition's `source`. Matched ignoring case.
    case sources(Set<String>)
    case matching(@Sendable (AgentToolDefinition) -> Bool)

    public func includes(_ tool: AgentToolDefinition) -> Bool {
        switch self {
        case .all:
            return true
        case .none:
            return false
        case .named(let names):
            return names.contains(tool.name)
        case .sources(let sources):
            let wanted = Set(sources.map { $0.lowercased() })
            let prefix = tool.name.range(of: "__").map { String(tool.name[..<$0.lowerBound]) }
            return [prefix, tool.source].compactMap { $0?.lowercased() }.contains { wanted.contains($0) }
        case .matching(let predicate):
            return predicate(tool)
        }
    }
}

/// The limits one agent's Code Mode runs keep to.
public struct CodeModeLimits: Sendable, Equatable {
    public var scriptBytes = 64 * 1024
    /// How long a script runs when `run_ocaml` doesn't say.
    public var defaultSeconds: Double = 60
    /// The longest `run_ocaml` may ask for.
    public var maxSeconds: Double = 300
    /// How many tool calls of one `Portal.all` batch run at a time.
    public var parallelCalls = 8
    /// The most calls one `Portal.all` batch may hold.
    public var batchCalls = 32
    /// How many of the agent's scripts may run at the same time.
    public var concurrentRuns = 2
    public var answerBytes = 64 * 1024
    public var stdoutBytes = 256 * 1024
    /// The runner's memory footprint past which the run is stopped.
    public var memoryBytes: UInt64 = 768 << 20
    /// Images and files the scripts' tools return, added to the run's result, up to this many bytes in all.
    public var mediaBytes = 3 * 1024 * 1024
    public var storedArgumentBytes = 16 * 1024
    public var storedResultBytes = 64 * 1024
    public var storedCalls = 200
    /// How many finished runs are kept for `inspect_run` and the host.
    public var keptRuns = 64

    public init() {}
}
