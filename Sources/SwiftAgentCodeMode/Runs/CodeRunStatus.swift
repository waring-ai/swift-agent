import Foundation

/// How a Code Mode run ended, or that it is still going.
public enum CodeRunStatus: String, Codable, Sendable {
    case running
    case ok
    /// The script raised an exception it didn't catch, such as `Portal.Tool_error`.
    case exception
    case error
    /// The script didn't compile, so no tool was called.
    case typeError = "type_error"
    case timeout
    case cancelled
    case memoryLimit = "memory_limit"
    /// The runner process failed or broke the protocol.
    case crashed

    /// Whether the script got past type-checking, so tools may have been called.
    public var ran: Bool { self != .typeError }
}
