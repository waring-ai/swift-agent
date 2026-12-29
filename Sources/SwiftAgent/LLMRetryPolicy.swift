//
//  LLMRetryPolicy.swift
//  SwiftAgent
//

import Foundation

/// Retries for one completion. Each request starts with its own retry limit and delay.
public struct LLMRetryPolicy: Sendable {
    /// Make a single attempt. The agent loop uses this unless the host opts in.
    public static let none = LLMRetryPolicy(maxRetries: 0)

    /// Retry a transient failure twice, waiting half a second and then one second.
    public static let transient = LLMRetryPolicy()

    /// How many more attempts to make after the first one.
    public let maxRetries: Int
    /// The wait before the first retry. It doubles after each retry up to 30 seconds.
    public let initialDelay: Duration
    private let additionalTransientError: @Sendable (any Error) -> Bool

    /// Supply `additionalTransientError` to recognize a provider's own temporary failures.
    /// Cancellation and loop control errors always propagate immediately.
    public init(
        maxRetries: Int = 2,
        initialDelay: Duration = .milliseconds(500),
        additionalTransientError: @escaping @Sendable (any Error) -> Bool = { _ in false }
    ) {
        self.maxRetries = max(0, maxRetries)
        self.initialDelay = min(max(.zero, initialDelay), Self.maximumDelay)
        self.additionalTransientError = additionalTransientError
    }

    static let maximumDelay = Duration.seconds(30)

    func isTransient(_ error: any Error) -> Bool {
        if error is CancellationError || error is AgentLoopError { return false }
        if let error = error as? URLError {
            switch error.code {
            case .cancelled:
                return false
            case .timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                 .dnsLookupFailed, .notConnectedToInternet:
                return true
            default:
                break
            }
        }
        if case let LLMError.api(status, _) = error,
           [408, 429, 500, 502, 503, 504].contains(status) {
            return true
        }
        return additionalTransientError(error)
    }
}
