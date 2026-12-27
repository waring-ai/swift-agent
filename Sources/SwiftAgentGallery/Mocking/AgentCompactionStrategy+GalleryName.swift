//
//  AgentCompactionStrategy+GalleryName.swift
//  SwiftAgentGallery
//

import SwiftAgent
import SwiftAgentUI

extension AgentCompactionStrategy {
    /// A short name for the strategy and its main settings, for a scenario's header.
    var galleryName: String {
        switch self {
        case .none:
            return "No compaction"
        case .searchableHistory(let tailTurns):
            return "Searchable history, last \(tailTurns)"
        case .observationMasking(let config):
            return "Masking, window \(config.window)"
        case .llmSummary(let config):
            return "Summary after \(config.accumulateTurns), keep \(config.tailTurns)"
        case .hybrid(let config):
            return "Hybrid, window \(config.masking.window)"
        case .archive(let config) where config.allowsModelArchiving:
            return "Self-managed, automatic archive at \(ContextMeasure.compact(config.tokenThreshold)) tokens"
        case .archive(let config):
            return "Archive at \(ContextMeasure.compact(config.tokenThreshold)) tokens, keep \(config.tailTurns)"
        }
    }
}
