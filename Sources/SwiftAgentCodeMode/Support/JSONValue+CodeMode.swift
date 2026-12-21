import Foundation
import SwiftAgent

// Readers for JSON Schemas and tool arguments. Reading a field that is missing, or a field of something that isn't an
// object, gives nil, so schema walks read as `schema["items"]["type"].string` without unwrapping each step.

extension JSONValue {
    var object: [String: JSONValue]? { objectValue }
    var array: [JSONValue]? { arrayValue }
    var string: String? { stringValue }
    var bool: Bool? { boolValue }
    var number: Double? { doubleValue }

    /// A whole number, whichever JSON number form carries it.
    var integer: Int? {
        switch self {
        case .int(let value):
            return value
        case .double(let value) where value.rounded() == value && abs(value) < 9.0e15:
            return Int(value)
        default:
            return nil
        }
    }
}

extension Optional where Wrapped == JSONValue {
    subscript(_ key: String) -> JSONValue? { self?[key] }
    var object: [String: JSONValue]? { self?.objectValue }
    var array: [JSONValue]? { self?.arrayValue }
    var string: String? { self?.stringValue }
    var bool: Bool? { self?.boolValue }
    var number: Double? { self?.doubleValue }
    var integer: Int? { self?.integer }
    /// Whether the value is absent or JSON null.
    var isAbsentOrNull: Bool { self == nil || self == .null }
}
