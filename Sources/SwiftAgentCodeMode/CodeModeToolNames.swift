import Foundation

/// The names Code Mode's four tools go by. They are unqualified by default (`run_ocaml`); a host that qualifies its
/// tools by source gives them a prefix, such as `portal__` for `portal__run_ocaml`.
public struct CodeModeToolNames: Sendable, Equatable, Hashable {
    public var prefix: String

    public init(prefix: String = "") {
        self.prefix = prefix
    }

    public var searchTools: String { prefix + "search_tools" }
    public var describeTools: String { prefix + "describe_tools" }
    public var runOCaml: String { prefix + "run_ocaml" }
    public var inspectRun: String { prefix + "inspect_run" }

    /// The four names, in the order the tools are listed.
    public var all: [String] { [searchTools, describeTools, runOCaml, inspectRun] }

    /// Which tool `name` is, or nil for any other name.
    func tool(named name: String) -> CodeModeMetaTool? {
        CodeModeMetaTool.allCases.first { self.name(of: $0) == name }
    }

    func name(of tool: CodeModeMetaTool) -> String {
        switch tool {
        case .searchTools: return searchTools
        case .describeTools: return describeTools
        case .runOCaml: return runOCaml
        case .inspectRun: return inspectRun
        }
    }
}

/// Code Mode's own tools, which an agent is given in place of, or beside, the tools its scripts call.
enum CodeModeMetaTool: CaseIterable, Sendable {
    case searchTools
    case describeTools
    case runOCaml
    case inspectRun
}
