import Foundation

/// One agent's recent Code Mode runs, for `inspect_run` and for the host, held in memory within a count and a size.
struct CodeRunStore {
    // MARK: - Properties

    var maxRuns = 64
    var maxBytes = 32 << 20
    private var runs: [String: (record: CodeRunRecord, bytes: Int)] = [:]
    /// Run ids, oldest first.
    private var order: [String] = []
    private var storedBytes = 0

    // MARK: - Runs

    mutating func newID() -> String {
        while true {
            let id = "r-" + String(format: "%06x", UInt32.random(in: 0..<0x100_0000))
            if runs[id] == nil {
                return id
            }
        }
    }

    mutating func save(_ record: CodeRunRecord) {
        remove(record.id)
        let bytes = Self.size(record)
        runs[record.id] = (record, bytes)
        order.append(record.id)
        storedBytes += bytes
        for id in order.dropLast(maxRuns) {
            remove(id)
        }
        while storedBytes > maxBytes, let oldest = order.first, oldest != record.id {
            remove(oldest)
        }
    }

    /// A run by id, or the latest for `last`.
    func record(_ id: String) -> CodeRunRecord? {
        if id == "last" {
            return order.last.flatMap { runs[$0]?.record }
        }
        return runs[id]?.record
    }

    /// Every kept run, newest first.
    var records: [CodeRunRecord] {
        order.reversed().compactMap { runs[$0]?.record }
    }

    // MARK: - Helpers

    private mutating func remove(_ id: String) {
        guard let entry = runs.removeValue(forKey: id) else {
            return
        }
        storedBytes -= entry.bytes
        order.removeAll { $0 == id }
    }

    static func size(_ record: CodeRunRecord) -> Int {
        let text = record.source.utf8.count + record.answers.utf8.count + record.stdout.utf8.count
            + (record.detail?.utf8.count ?? 0)
        return text + record.calls.reduce(0) { total, call in
            let arguments = (try? JSONEncoder().encode(call.arguments).count) ?? 0
            return total + call.name.utf8.count + arguments + (call.result?.utf8.count ?? 0) + (call.error?.utf8.count ?? 0)
        }
    }
}
