import Foundation
import SwiftAgent

/// Typed OCaml bindings for the tools a Code Mode script may call: one module per tool source (`Github`), one function
/// per tool (`Github.search_issues`). The same model produces the prelude the runner evaluates and the signatures
/// `describe_tools` shows, so the two cannot drift.
///
/// Required schema properties become labelled arguments (`~query`), optional ones optional arguments (`?limit`), and
/// every function ends with `()`. A tool with an output schema returns OCaml records (`CodeModeResultType`), defined in a
/// `<Module>_types` module that the module includes and the prelude opens, so scripts can write `issue.title` without
/// qualifying the field. Other tools return `Yojson.Safe.t`.
struct CodeModeBindings: Sendable {
    struct Parameter: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case string, int, float, bool, strings, ints, json
            var ocamlType: String {
                switch self {
                case .string: return "string"
                case .int: return "int"
                case .float: return "float"
                case .bool: return "bool"
                case .strings: return "string list"
                case .ints: return "int list"
                case .json: return "Yojson.Safe.t"
                }
            }
            /// The `Portal.Args` function that encodes a value of this kind.
            var builder: String {
                switch self {
                case .string: return "str"
                case .int: return "int"
                case .float: return "float"
                case .bool: return "bool"
                case .strings: return "strs"
                case .ints: return "ints"
                case .json: return "json"
                }
            }
        }
        var label: String
        /// The JSON property name.
        var key: String
        var kind: Kind
        var required: Bool
        var nullable: Bool
        var description: String?
        var choices: [String]
        /// What to build for a `Yojson.Safe.t` argument, sketched from its schema, such as `{ name: string; color?: string } list`.
        var shape: String? = nil

        // JSON-valued parameters already carry null directly.
        private var usesNullableOption: Bool { required && nullable && kind != .json }

        var ocamlType: String {
            usesNullableOption ? kind.ocamlType + " option" : kind.ocamlType
        }

        var encodedField: String {
            let key = CodeModeBindings.literal(self.key)
            let builder = "A_.\(kind.builder)"
            guard required else { return "A_.opt \(builder) \(key) \(label)" }
            guard usesNullableOption else { return "\(builder) \(key) \(label)" }
            return "(match \(label) with None -> A_.json \(key) `Null | Some value -> \(builder) \(key) value)"
        }
    }

    struct Function: Sendable {
        var module: String
        var name: String
        var tool: AgentToolDefinition
        var parameters: [Parameter]
        /// The records this tool returns, when its output schema has them.
        var result: CodeModeResultType? = nil
        var path: String { module + "." + name }
        /// A sketch of what the tool returns, from its output schema, such as `{ id: int; url?: string }`.
        var returns: String? { tool.outputSchema.map { CodeModeBindings.shape($0, root: $0) } }
        var signature: String {
            let arguments = parameters.map { ($0.required ? "" : "?") + $0.label + ":" + $0.ocamlType }
            return (arguments + ["unit", result?.name ?? "Yojson.Safe.t"]).joined(separator: " -> ")
        }
        var definition: String {
            let labels = parameters.map { ($0.required ? "~" : "?") + $0.label }
            let fields = parameters.map(\.encodedField)
            let call = "Portal.call \(CodeModeBindings.literal(tool.name)) (A_.obj [\(fields.joined(separator: "; "))])"
            return "let \(([name] + labels + ["()"]).joined(separator: " ")) = " + (result.map { "\($0.decoder) (\(call))" } ?? call)
        }
    }

    /// A service or app whose tools scripts can call: a definition's `source`, or else the `source__` prefix.
    struct Provider: Equatable, Sendable {
        var name: String
        var modules: [String]
    }

    /// What separates a tool's source from its name in a qualified name, such as `github__search_issues`.
    static let separator = "__"

    /// Modules in display order, each with its functions sorted by name.
    let modules: [(name: String, functions: [Function])]
    /// Tool providers in display order, without individual tool names.
    let providers: [Provider]
    private let byModule: [String: [Function]]
    private let byTool: [String: Function]
    /// The module holding a tool module's result types, for modules that have any.
    private let typesModules: [String: String]

    /// `defaultModule` holds tools whose name has no `source__` prefix and whose definition names no `source`.
    init(tools: [AgentToolDefinition], defaultModule: String = "Tools") {
        var grouped: [String: [Function]] = [:]
        var moduleForSlug: [String: String] = [:]
        var order: [String] = []
        var bySource: [String: Set<String>] = [:]
        for tool in tools.sorted(by: { $0.name < $1.name }) {
            let parts = tool.name.components(separatedBy: Self.separator)
            let slug = parts.count > 1 ? parts[0] : (tool.source ?? defaultModule)
            let local = parts.count > 1 ? parts.dropFirst().joined(separator: "_") : tool.name
            let module: String
            if let existing = moduleForSlug[slug] {
                module = existing
            } else {
                module = Self.unique(Self.moduleName(slug), taken: Set(order))
                moduleForSlug[slug] = module
                order.append(module)
            }
            let name = Self.unique(Self.valueName(local), taken: Set(grouped[module, default: []].map(\.name)))
            let function = Function(module: module, name: name, tool: tool, parameters: Self.parameters(tool.parameters))
            grouped[module, default: []].append(function)
            bySource[tool.source ?? slug, default: []].insert(module)
        }
        order.sort()
        var typesModules: [String: String] = [:]
        for module in order {
            var functions = grouped[module, default: []].sorted { $0.name < $1.name }
            var taken: Set<String> = []
            for index in functions.indices {
                guard let schema = functions[index].tool.outputSchema else {
                    continue
                }
                functions[index].result = CodeModeResultType(schema: schema, function: functions[index].name, taken: &taken)
            }
            grouped[module] = functions
            if functions.contains(where: { $0.result != nil }) {
                typesModules[module] = Self.unique(module + "_types", taken: Set(order).union(Self.reservedModules))
            }
        }
        self.typesModules = typesModules
        modules = order.map { ($0, grouped[$0, default: []]) }
        providers = bySource
            .sorted { lhs, rhs in
                let left = lhs.key.lowercased()
                let right = rhs.key.lowercased()
                return left != right ? left < right : lhs.key < rhs.key
            }
            .map { source, modules in Provider(name: source, modules: modules.sorted()) }
        byModule = grouped
        byTool = Dictionary(grouped.values.flatMap { $0 }.map { ($0.tool.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var functions: [Function] { modules.flatMap(\.functions) }

    /// A function by qualified tool name (`github__search_issues`) or path (`Github.search_issues`).
    func function(named name: String) -> Function? {
        if let function = byTool[name] { return function }
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, let module = module(named: parts[0]) else { return nil }
        return byModule[module]?.first { $0.name == parts[1] }
    }
    /// A module by name, ignoring case.
    func module(named name: String) -> String? {
        if byModule[name] != nil { return name }
        return byModule.keys.first { $0.lowercased() == name.lowercased() }
    }
    func functions(inModule module: String) -> [Function] { byModule[module] ?? [] }

    // MARK: Prelude

    /// The OCaml the runner evaluates before `source`: only the functions `source` names as `Module.function`, or a
    /// whole module when it is used another way (`open Github`, `Github.(...)`). Every function costs compile time
    /// in the runner, so the full catalog is never sent.
    func prelude(for source: String) -> (text: String, modules: [String]) {
        var wanted: [String: Set<String>] = [:], whole: Set<String> = []
        let pattern = #"\b([A-Z][A-Za-z0-9_]*)(?:\s*\.\s*([a-z_][A-Za-z0-9_']*))?"#
        // The pattern is a constant that compiles.
        let expression = try! NSRegularExpression(pattern: pattern)
        let text = source as NSString
        for match in expression.matches(in: source, range: NSRange(location: 0, length: text.length)) {
            let module = text.substring(with: match.range(at: 1))
            guard byModule[module] != nil else { continue }
            if match.range(at: 2).location != NSNotFound { wanted[module, default: []].insert(text.substring(with: match.range(at: 2))) }
            else { whole.insert(module) }
        }
        var lines = ["module A_ = Portal.Args"], included: [String] = [], opened: [String] = []
        for (module, functions) in modules where whole.contains(module) || wanted[module] != nil {
            let chosen = whole.contains(module) ? functions : functions.filter { wanted[module, default: []].contains($0.name) }
            included.append(module)
            let results = chosen.compactMap(\.result)
            if let types = typesModules[module], !results.isEmpty {
                if opened.isEmpty { lines.append(CodeModeResultType.support) }
                lines.append("module \(types) = struct")
                lines += results.flatMap { $0.definition.components(separatedBy: "\n") }.map { "  " + $0 }
                lines.append("end")
                opened.append(types)
            }
            lines.append("module \(module) = struct")
            if let types = typesModules[module], !results.isEmpty { lines.append("  include \(types)") }
            lines += chosen.map { "  " + $0.definition }
            lines.append("end")
        }
        // Opened last, so record fields resolve in the script without a module path and no function is shadowed.
        lines += opened.map { "open \($0)" }
        return (lines.joined(separator: "\n") + "\n", included)
    }

    // MARK: Search

    /// Functions matching every word of `query` somewhere, best first: name matches count most, then description
    /// and source.
    func search(_ query: String, limit: Int) -> [Function] {
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !words.isEmpty else { return [] }
        let scored = functions.compactMap { function -> (Function, Int)? in
            let name = (function.path + " " + function.tool.name).lowercased()
            let description = function.tool.description.lowercased()
            let source = (function.tool.source ?? "").lowercased()
            var score = 0, matched = 0
            for word in words {
                var hit = 0
                if name.contains(word) { hit += 3 }
                if description.contains(word) { hit += 1 }
                if source.contains(word) { hit += 1 }
                if hit > 0 { matched += 1 }
                score += hit
            }
            guard matched > 0 else { return nil }
            // Results matching every word rank above any that match only some.
            return (function, score + (matched == words.count ? 100 : 0))
        }
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.path < $1.0.path }.prefix(limit).map(\.0)
    }

    // MARK: Naming

    static let keywords: Set<String> = [
        "and", "as", "assert", "asr", "begin", "class", "constraint", "do", "done", "downto", "effect", "else", "end",
        "exception", "external", "false", "for", "fun", "function", "functor", "if", "in", "include", "inherit",
        "initializer", "land", "lazy", "let", "lor", "lsl", "lsr", "lxor", "match", "method", "mod", "module", "mutable",
        "new", "nonrec", "object", "of", "open", "or", "private", "rec", "sig", "struct", "then", "to", "true", "try",
        "type", "val", "virtual", "when", "while", "with",
    ]
    /// Modules scripts rely on; a tool source with one of these names gets a `_tools` suffix instead of shadowing it.
    static let reservedModules: Set<String> = [
        "Stdlib", "Portal", "Yojson", "A_", "List", "Array", "String", "Bytes", "Char", "Int", "Float", "Bool", "Option",
        "Result", "Seq", "Map", "Set", "Hashtbl", "Buffer", "Printf", "Format", "Scanf", "Sys", "Fun", "Lazy", "Uchar",
        "Int32", "Int64", "Random", "Printexc", "Queue", "Stack", "Either", "In_channel", "Out_channel", "Filename", "Unit",
    ]

    static func moduleName(_ slug: String) -> String {
        var name = identifier(slug)
        if let first = name.first, first.isNumber || first == "_" { name = "M_" + name }
        name = name.prefix(1).uppercased() + name.dropFirst()
        return reservedModules.contains(name) ? name + "_tools" : name
    }

    static func valueName(_ text: String) -> String {
        var name = identifier(text)
        if let first = name.first {
            if first.isNumber { name = "t_" + name }
            else if first.isUppercase { name = first.lowercased() + name.dropFirst() }
        }
        if name.isEmpty || name == "_" { name = "tool" }
        return keywords.contains(name) ? name + "_" : name
    }

    /// ASCII letters, digits and underscores; anything else becomes `_`.
    private static func identifier(_ text: String) -> String {
        String(text.unicodeScalars.map { scalar -> Character in
            let allowed = ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "_"
            return allowed ? Character(scalar) : "_"
        })
    }

    private static func unique(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        var attempt = 2
        while taken.contains("\(name)_\(attempt)") { attempt += 1 }
        return "\(name)_\(attempt)"
    }

    /// An OCaml string literal.
    static func literal(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            default:
                if scalar.value < 0x20 { result += String(format: "\\%03d", scalar.value) } else { result.unicodeScalars.append(scalar) }
            }
        }
        return result + "\""
    }

    // MARK: Schemas

    static func parameters(_ schema: JSONValue) -> [Parameter] {
        let properties = schema["properties"].object ?? [:]
        let required = Set(schema["required"].array?.compactMap(\.string) ?? [])
        var taken: Set<String> = ["unit"], result: [Parameter] = []
        for key in properties.keys.sorted() {
            guard let property = properties[key] else {
                continue
            }
            let (kind, nullable) = kind(property)
            let label = unique(valueName(key), taken: taken)
            taken.insert(label)
            let sketch = kind == .json ? shape(property, root: schema) : nil
            result.append(Parameter(
                label: label,
                key: key,
                kind: kind,
                required: required.contains(key),
                nullable: nullable,
                description: property["description"].string,
                choices: property["enum"].array?.compactMap(\.string) ?? [],
                shape: sketch == "json" ? nil : sketch
            ))
        }
        // Optional arguments first, as OCaml style has it; callers name them, so the order does not matter to them.
        return result.filter { !$0.required } + result.filter(\.required)
    }

    /// How deep `shape` describes nested objects and lists before it calls the rest `json`.
    static let maxShapeDepth = 4

    /// An OCaml-flavoured sketch of the values `schema` describes, for `describe_tools`: records with `?` on
    /// optional fields, `list`, `option` for nullable values, and `|` between alternatives. Local `$ref`s are followed
    /// within `root`; anything deeper than `maxShapeDepth` or without a type is `json`.
    static func shape(_ schema: JSONValue, root: JSONValue, depth: Int = 0) -> String {
        guard depth <= maxShapeDepth else { return "json" }
        if let ref = schema["$ref"].string, let target = resolve(ref, in: root) {
            return shape(target, root: root, depth: depth + 1)
        }
        for combinator in ["anyOf", "oneOf"] {
            if let options = schema[combinator].array, !options.isEmpty {
                return options.map { shape($0, root: root, depth: depth + 1) }.joined(separator: " | ")
            }
        }
        if let choices = schema["enum"].array?.compactMap(\.string), !choices.isEmpty {
            return choices.map { "\"\($0)\"" }.joined(separator: " | ")
        }
        var types = schema["type"].array?.compactMap(\.string) ?? schema["type"].string.map { [$0] } ?? []
        let nullable = types.contains("null") && types.count > 1
        types.removeAll { $0 == "null" && nullable }
        let base = types.map { type -> String in
            switch type {
            case "object": return recordShape(schema, root: root, depth: depth)
            case "array":
                let item = schema["items"].isAbsentOrNull ? "json" : shape(schema["items"] ?? .null, root: root, depth: depth + 1)
                return (item.contains(" ") && !item.hasPrefix("{") ? "(\(item))" : item) + " list"
            case "string": return "string"
            case "integer": return "int"
            case "number": return "float"
            case "boolean": return "bool"
            case "null": return "null"
            default: return "json"
            }
        }.joined(separator: " | ")
        guard !base.isEmpty else { return schema["properties"].object != nil ? recordShape(schema, root: root, depth: depth) : "json" }
        return nullable ? (base.contains(" ") && !base.hasPrefix("{") ? "(\(base))" : base) + " option" : base
    }

    private static func recordShape(_ schema: JSONValue, root: JSONValue, depth: Int) -> String {
        guard let properties = schema["properties"].object, !properties.isEmpty else { return "object" }
        guard depth < maxShapeDepth else { return "{ … }" }
        let required = Set(schema["required"].array?.compactMap(\.string) ?? [])
        let fields = properties.keys.sorted().map { key in
            key + (required.contains(key) ? "" : "?") + ": " + shape(properties[key] ?? .null, root: root, depth: depth + 1)
        }
        return "{ " + fields.joined(separator: "; ") + " }"
    }

    private static func resolve(_ ref: String, in root: JSONValue) -> JSONValue? {
        guard ref.hasPrefix("#") else { return nil }
        var value = root
        for token in ref.dropFirst().split(separator: "/") {
            let key = token.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
            if let next = value.object?[key] { value = next }
            else if let items = value.array, let offset = Int(key), items.indices.contains(offset) { value = items[offset] }
            else { return nil }
        }
        return value
    }

    private static func kind(_ property: JSONValue) -> (Parameter.Kind, nullable: Bool) {
        var types = property["type"].array?.compactMap(\.string) ?? property["type"].string.map { [$0] } ?? []
        let nullable = types.contains("null")
            && (property["enum"].array?.contains(.null) ?? true)
            && (property.object?["const"].map { $0 == .null } ?? true)
        types.removeAll { $0 == "null" }
        guard types.count == 1 else { return (.json, nullable) }
        switch types[0] {
        case "string": return (.string, nullable)
        case "integer": return (.int, nullable)
        case "number": return (.float, nullable)
        case "boolean": return (.bool, nullable)
        case "array":
            switch property["items"]["type"].string {
            case "string": return (.strings, nullable)
            case "integer": return (.ints, nullable)
            default: return (.json, nullable)
            }
        default: return (.json, nullable)
        }
    }
}
