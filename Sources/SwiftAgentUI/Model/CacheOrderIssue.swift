//
//  CacheOrderIssue.swift
//  SwiftAgentUI
//
//  Providers cache a prompt's longest unchanged prefix, so a section that
//  changes often placed before one that rarely does costs the cache
//  everything after it. These checks find such sections from the stability
//  each declares.
//

import SwiftAgent

/// A prompt section that changes more often than a section after it, so every change to it also
/// invalidates the prompt cache for the steadier section.
public struct CacheOrderIssue: Sendable, Equatable, Identifiable {
    /// The section that changes more often.
    public var volatile: ContextSection
    /// The first steadier section placed after it.
    public var steadier: ContextSection

    public var id: String { volatile.id + ">" + steadier.id }

    /// Each non-empty section with a declared stability that precedes a steadier one, paired with the first
    /// such steadier section. Sections that declare no stability are skipped.
    public static func issues(in sections: [ContextSection]) -> [CacheOrderIssue] {
        let ranked = sections.filter { !$0.text.isEmpty && $0.stability != nil }
        var issues: [CacheOrderIssue] = []
        for (index, section) in ranked.enumerated() {
            guard let rank = section.stability?.rank,
                  let later = ranked[(index + 1)...].first(where: { ($0.stability?.rank ?? .max) < rank })
            else { continue }
            issues.append(CacheOrderIssue(volatile: section, steadier: later))
        }
        return issues
    }
}

public extension ContextSection.Stability {
    /// Lower is steadier: `fixed` is 0, `round` is 3.
    var rank: Int {
        switch self {
        case .fixed: return 0
        case .session: return 1
        case .turn: return 2
        case .round: return 3
        }
    }

    /// A short name for the stability, as badges show it.
    var label: String { rawValue.capitalized }
}
