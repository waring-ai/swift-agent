//
//  ConversationTurn.swift
//  SwiftAgentUI
//
//  A conversation's entries grouped by the turn that added them, as the
//  transcript shows them. Entries from history that predates turn ids are
//  grouped by run, so a conversation read from plain messages still reads in
//  order.
//

import SwiftAgent

/// The entries one turn added to a conversation, in order.
public struct ConversationTurn: Sendable, Equatable, Identifiable {
    /// The turn's id, or the first entry's id when the entries predate turn ids.
    public var id: String
    /// The turn that added the entries; nil for history recorded before turns had ids.
    public var turnID: String?
    /// Which turn of the conversation this is, counting from 1.
    public var number: Int
    public var entries: [ContextEntry]

    /// How many model rounds the turn took, as far as its entries say.
    public var rounds: Int { entries.compactMap(\.round).max() ?? 0 }

    /// Groups `entries` by turn, keeping their order. A turn whose entries are interleaved with
    /// another's, as a host-placed update can leave them, is split where the interleaving happens.
    public static func turns(in entries: [ContextEntry]) -> [ConversationTurn] {
        var turns: [ConversationTurn] = []
        for entry in entries {
            if let last = turns.last, last.turnID == entry.turnID {
                turns[turns.count - 1].entries.append(entry)
            } else {
                turns.append(ConversationTurn(
                    id: entry.turnID.map { "\($0)#\(turns.count)" } ?? entry.id,
                    turnID: entry.turnID,
                    number: turns.count + 1,
                    entries: [entry]
                ))
            }
        }
        return turns
    }
}
