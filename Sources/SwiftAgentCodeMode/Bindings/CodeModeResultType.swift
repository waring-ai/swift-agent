import Foundation
import SwiftAgent

/// OCaml record types for what a tool returns, generated from its output schema, so a Code Mode script reads
/// `issue.title` instead of picking through JSON. A result that doesn't fit raises
/// `Portal.Tool_error` naming where.
///
/// Every object with properties becomes a record, named `<function>_result` at the root and after its path below it
/// (`get_issue_labels`), or after its definition when reached through a local `$ref`. Optional and nullable values
/// are `option`, arrays `list`, and maps (`additionalProperties` without properties) `(string * _) list`. What OCaml
/// cannot say plainly (unions, mixed enums, untyped values, anything past `maxDepth`) stays `Yojson.Safe.t`.
///
/// OCaml's `int` is 32-bit under js_of_ocaml, so an integer is `int` only when its schema bounds it to that range;
/// otherwise it is `float`, which holds every integer up to 2^53 exactly, such as database ids and millisecond times.
struct CodeModeResultType: Equatable, Sendable {
    indirect enum Kind: Equatable, Sendable {
        case string, int, float, bool, json
        case list(Kind), option(Kind), assoc(Kind), record(String)

        var ocaml: String {
            switch self {
            case .string: return "string"
            case .int: return "int"
            case .float: return "float"
            case .bool: return "bool"
            case .json: return "Yojson.Safe.t"
            case .list(let item): return item.ocaml + " list"
            case .option(let item): return item.ocaml + " option"
            case .assoc(let value): return "(string * \(value.ocaml)) list"
            case .record(let name): return name
            }
        }

        /// The decoder in the prelude's `D_` module, or the generated one for a record.
        var decoder: String {
            switch self {
            case .string: return "D_.string"
            case .int: return "D_.int"
            case .float: return "D_.float"
            case .bool: return "D_.bool"
            case .json: return "D_.json"
            case .list(let item): return "(D_.list \(item.decoder))"
            case .option(let item): return "(D_.option \(item.decoder))"
            case .assoc(let value): return "(D_.assoc \(value.decoder))"
            case .record(let name): return CodeModeResultType.decoder(of: name)
            }
        }
    }

    struct Field: Equatable, Sendable {
        var label: String
        /// The JSON property name.
        var key: String
        var kind: Kind
        var description: String?
        /// The strings the field may hold, when its schema lists them.
        var choices: [String] = []
    }

    struct Record: Equatable, Sendable {
        var name: String
        var fields: [Field]
    }

    /// How deep objects nest before the rest is `Yojson.Safe.t`.
    static let maxDepth = 6
    /// Fields across all of one tool's records; an object that would pass this stays `Yojson.Safe.t`, since every field
    /// costs compile time in the runner.
    static let maxFields = 200

    /// The root record's type name.
    let name: String
    /// Every record, the root first.
    let records: [Record]

    /// Turns the tool's JSON, as `Portal.call` and `Portal.all` return it, into the root record.
    var decoder: String { name + "_of_yojson" }

    /// The types for a function's output schema, or nil when its root is not an object with properties. `taken` holds the
    /// type names already used in the module, and gains these.
    init?(schema: JSONValue, function: String, taken: inout Set<String>) {
        var builder = Builder(root: schema, prefix: function, taken: taken)
        var target = schema, ref: String?
        if let pointer = schema["$ref"].string, let resolved = builder.resolve(pointer) { target = resolved; ref = pointer }
        guard case .record(let name) = builder.record(target, name: function + "_result", depth: 0, ref: ref) else { return nil }
        self.name = name
        records = builder.records
        taken = builder.taken
    }

    static func decoder(of record: String) -> String { "_d_" + record }

    // MARK: OCaml

    /// The type group and decoders the prelude defines.
    var definition: String {
        let types = records.enumerated().map { index, record in
            (index == 0 ? "type " : "and ") + record.name + " = { "
                + record.fields.map { "\($0.label) : \($0.kind.ocaml)" }.joined(separator: "; ") + " }"
        }
        let decoders = records.enumerated().map { index, record in
            let fields = record.fields.map { "\($0.label) = D_.field \($0.kind.decoder) \(CodeModeBindings.literal($0.key)) f p" }
            return (index == 0 ? "let rec " : "and ") + "\(Self.decoder(of: record.name)) p j = let f = D_.fields p j in "
                + "({ \(fields.joined(separator: "; ")) } : \(record.name))"
        }
        return (types + decoders + ["let \(decoder) j = \(Self.decoder(of: name)) \"$\" j"]).joined(separator: "\n")
    }

    /// The types as `describe_tools` shows them: one line per record when it is short and plain, otherwise one
    /// field per line with the JSON name where it differs and the schema's description.
    func describe(indent: String) -> [String] {
        records.enumerated().flatMap { index, record -> [String] in
            let head = indent + (index == 0 ? "type " : "and ") + record.name + " = {"
            let plain = record.fields.allSatisfy { $0.description == nil && $0.choices.isEmpty && $0.label == $0.key }
            let line = head + " " + record.fields.map { "\($0.label) : \($0.kind.ocaml)" }.joined(separator: "; ") + " }"
            if plain && line.count <= 120 { return [line] }
            let fields = record.fields.map { field -> String in
                var text = indent + "  \(field.label) : \(field.kind.ocaml);"
                if field.label != field.key { text += " (* \"\(field.key)\" *)" }
                var doc = field.description.map { [CodeModeReport.oneLine($0, 200)] } ?? []
                if !field.choices.isEmpty { doc.append(CodeModeReport.choices(field.choices)) }
                if !doc.isEmpty { text += " (** " + doc.joined(separator: " ").replacingOccurrences(of: "*)", with: "* )") + " *)" }
                return text
            }
            return [head] + fields + [indent + "}"]
        }
    }

    /// The decoders every typed function relies on. A value that does not fit raises `Portal.Tool_error` naming where, in
    /// the validator's path syntax. A missing field decodes as null, so only an optional one may be absent.
    static let support = #"""
    module D_ = struct
      let fail p e j =
        let got = match j with
          | `Null -> "null" | `Bool _ -> "a boolean" | `Int _ | `Intlit _ | `Float _ -> "a number"
          | `String _ -> "a string" | `List _ -> "a list" | `Assoc _ -> "an object" in
        raise (Portal.Tool_error (Printf.sprintf "The tool's result does not fit its type at %s: expected %s, got %s." p e got))
      let string p = function `String s -> s | j -> fail p "a string" j
      let int p = function
        | `Int i -> i
        | `Float f when Float.is_integer f && Float.abs f < 2147483648. -> int_of_float f
        | j -> fail p "a 32-bit integer" j
      let float p = function
        | `Float f -> f | `Int i -> float_of_int i
        | `Intlit s as j -> (match float_of_string_opt s with Some f -> f | None -> fail p "a number" j)
        | j -> fail p "a number" j
      let bool p = function `Bool b -> b | j -> fail p "a boolean" j
      let json _ j = j
      let option d p = function `Null -> None | j -> Some (d p j)
      let list d p = function
        | `List l -> List.mapi (fun i x -> d (p ^ "[" ^ string_of_int i ^ "]") x) l
        | j -> fail p "a list" j
      let assoc d p = function `Assoc l -> List.map (fun (k, v) -> (k, d (p ^ "." ^ k) v)) l | j -> fail p "an object" j
      let fields p = function `Assoc l -> l | j -> fail p "an object" j
      let field d k l p =
        let p = p ^ "." ^ k in
        match List.assoc_opt k l with
        | Some v -> d p v
        | None -> (
            try d p `Null
            with Portal.Tool_error _ -> raise (Portal.Tool_error (Printf.sprintf "The tool's result does not fit its type: %s is missing." p)))
    end
    """#
}

// MARK: - Building

private struct Builder {
    let root: JSONValue
    let prefix: String
    var taken: Set<String>
    var records: [CodeModeResultType.Record] = []
    /// Records already made for a `$ref`, so shared and recursive definitions are one type.
    private var references: [String: String] = [:]
    /// References being followed to something other than an object, which could otherwise loop.
    private var following: Set<String> = []
    private var budget = CodeModeResultType.maxFields

    init(root: JSONValue, prefix: String, taken: Set<String>) {
        self.root = root; self.prefix = prefix; self.taken = taken
    }

    typealias Kind = CodeModeResultType.Kind

    mutating func kind(_ schema: JSONValue, path: String, depth: Int) -> Kind {
        guard depth <= CodeModeResultType.maxDepth else { return .json }
        if let ref = schema["$ref"].string { return reference(ref, depth: depth) }
        for combinator in ["anyOf", "oneOf"] {
            guard let options = schema[combinator].array, !options.isEmpty else { continue }
            let others = options.filter { !isNull($0) }
            guard others.count == 1 else { return .json }
            return optional(kind(others[0], path: path, depth: depth + 1), others.count < options.count)
        }
        if let parts = schema["allOf"].array, !parts.isEmpty {
            if parts.count == 1 { return kind(parts[0], path: path, depth: depth + 1) }
            return merge(parts).map { kind($0, path: path, depth: depth + 1) } ?? .json
        }
        if let values = schema["enum"].array, !values.isEmpty {
            let present = values.filter { $0 != .null }
            guard let base = constant(present) else { return .json }
            return optional(base, present.count < values.count)
        }
        if let value = schema.object?["const"] { return constant([value]) ?? .json }
        var types = schema["type"].array?.compactMap(\.string) ?? schema["type"].string.map { [$0] } ?? []
        let nullable = types.contains("null")
        types.removeAll { $0 == "null" }
        if types.isEmpty, schema["properties"].object != nil { types = ["object"] }
        guard types.count == 1 else { return .json }
        let base: Kind
        switch types[0] {
        case "string": base = .string
        case "integer": base = fitsInt(schema["minimum"].number ?? schema["exclusiveMinimum"].number,
                                       schema["maximum"].number ?? schema["exclusiveMaximum"].number) ? .int : .float
        case "number": base = .float
        case "boolean": base = .bool
        case "array":
            // A tuple (an items array or prefixItems) has no single element type.
            if let items = schema.object?["items"], items.object != nil, schema["prefixItems"].isAbsentOrNull {
                base = .list(kind(items, path: path, depth: depth + 1))
            } else { base = .list(.json) }
        case "object": base = record(schema, name: path, depth: depth, ref: nil)
        default: return .json
        }
        return optional(base, nullable)
    }

    /// A record for an object with properties, a map for one with only `additionalProperties`, or `Yojson.Safe.t`.
    mutating func record(_ schema: JSONValue, name wanted: String, depth: Int, ref: String?) -> Kind {
        let properties = schema["properties"].object ?? [:]
        guard !properties.isEmpty else {
            if let values = schema.object?["additionalProperties"], values.object != nil {
                return .assoc(kind(values, path: wanted, depth: depth + 1))
            }
            return .json
        }
        guard properties.count <= budget else { return .json }
        budget -= properties.count
        let name = Self.unique(wanted, taken: taken)
        taken.insert(name)
        if let ref { references[ref] = name }
        let index = records.count
        records.append(.init(name: name, fields: []))
        let required = Set(schema["required"].array?.compactMap(\.string) ?? [])
        var labels: Set<String> = [], fields: [CodeModeResultType.Field] = []
        for key in properties.keys.sorted() {
            guard let property = properties[key] else {
                continue
            }
            let label = Self.unique(CodeModeBindings.valueName(key), taken: labels)
            labels.insert(label)
            // Children are named after this record's path, so the root's fields read get_issue_labels, not get_issue_result_labels.
            let base = index == 0 ? prefix : name
            let fieldKind = kind(property, path: base + "_" + label, depth: depth + 1)
            fields.append(.init(label: label, key: key, kind: optional(fieldKind, !required.contains(key)),
                                description: property["description"].string, choices: choices(property, depth: 0)))
        }
        records[index].fields = fields
        return .record(name)
    }

    private mutating func reference(_ ref: String, depth: Int) -> Kind {
        if let name = references[ref] { return .record(name) }
        guard !following.contains(ref), let target = resolve(ref) else { return .json }
        following.insert(ref)
        defer { following.remove(ref) }
        let definition = CodeModeBindings.valueName(String(ref.split(separator: "/").last ?? "value"))
        let path = prefix + "_" + definition
        let isObject = target["properties"].object.map { !$0.isEmpty } ?? false
        return isObject ? record(target, name: path, depth: depth, ref: ref) : kind(target, path: path, depth: depth + 1)
    }

    /// The strings an enum or const allows, looking through a reference, a nullable union and array items, so
    /// `state : string` and `tags : string list` can say which values to match.
    private func choices(_ schema: JSONValue, depth: Int) -> [String] {
        guard depth < 4 else { return [] }
        if let ref = schema["$ref"].string { return resolve(ref).map { choices($0, depth: depth + 1) } ?? [] }
        for combinator in ["anyOf", "oneOf"] {
            guard let options = schema[combinator].array else { continue }
            let others = options.filter { !isNull($0) }
            return others.count == 1 ? choices(others[0], depth: depth + 1) : []
        }
        if let values = schema["enum"].array {
            let strings = values.compactMap(\.string)
            return strings.count == values.filter({ $0 != .null }).count ? strings : []
        }
        if let value = schema.object?["const"]?.string { return [value] }
        if schema["type"].string == "array", let items = schema.object?["items"], items.object != nil {
            return choices(items, depth: depth + 1)
        }
        return []
    }

    func resolve(_ ref: String) -> JSONValue? {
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

    private func isNull(_ schema: JSONValue) -> Bool {
        let target = schema["$ref"].string.flatMap(resolve) ?? schema
        return target["type"].string == "null" || target["type"].array == [.string("null")]
            || target.object?["const"] == .null || target["enum"].array == [.null]
    }

    /// One object schema from `allOf` parts that are all objects, or nil.
    private func merge(_ parts: [JSONValue]) -> JSONValue? {
        var properties: [String: JSONValue] = [:], required: [JSONValue] = []
        for part in parts {
            let target = part["$ref"].string.flatMap(resolve) ?? part
            guard let more = target["properties"].object else { return nil }
            properties.merge(more) { first, _ in first }
            required += target["required"].array ?? []
        }
        return .object(["type": .string("object"), "properties": .object(properties), "required": .array(required)])
    }

    /// The kind of enum or const values that all share one.
    private func constant(_ values: [JSONValue]) -> Kind? {
        guard !values.isEmpty else { return nil }
        if values.allSatisfy({ $0.string != nil }) { return .string }
        if values.allSatisfy({ $0.bool != nil }) { return .bool }
        let numbers = values.compactMap(\.number)
        guard numbers.count == values.count else { return nil }
        return numbers.allSatisfy { $0.rounded() == $0 } && fitsInt(numbers.min(), numbers.max()) ? .int : .float
    }

    private func fitsInt(_ minimum: Double?, _ maximum: Double?) -> Bool {
        guard let minimum, let maximum else { return false }
        return minimum >= -2_147_483_648 && maximum <= 2_147_483_647
    }

    private func optional(_ kind: Kind, _ isOptional: Bool) -> Kind {
        guard isOptional else { return kind }
        switch kind {
        case .option, .json: return kind
        default: return .option(kind)
        }
    }

    private static func unique(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        var attempt = 2
        while taken.contains("\(name)_\(attempt)") { attempt += 1 }
        return "\(name)_\(attempt)"
    }
}
