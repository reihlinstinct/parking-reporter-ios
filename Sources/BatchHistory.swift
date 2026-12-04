import Foundation

/// Batch history grouping (feature 1 of 5, slice 3).
/// Design: docs/MULTI_SUBMISSION_2026_12.md, "History". Batch membership is
/// carried in the report's stable id (its journal file name), so grouping
/// needs no journal schema change and no separate manifest file: a scan of
/// the existing journal already contains everything history needs.

/// Naming convention for batch submissions. The result satisfies the
/// journal store's stable-id charset (`^[A-Za-z0-9-]+$`), so a batch member
/// is an ordinary per-report journal in every other respect: one file, one
/// state machine, the same no-replay rules.
enum BatchNaming {
    /// stableId/journalName for vehicle `vehicleIndex` (0-based, send order)
    /// of batch `batchID`.
    static func stableId(batchID: UUID, vehicleIndex: Int) -> String {
        "batch-\(batchID.uuidString.lowercased())-\(vehicleIndex)"
    }

    /// Parses a stable id back into batch membership. nil means the report
    /// was sent outside any batch and stands alone in history.
    static func parse(_ stableId: String) -> (batchID: UUID, vehicleIndex: Int)? {
        guard stableId.hasPrefix("batch-") else { return nil }
        let rest = stableId.dropFirst("batch-".count)
        guard let dash = rest.lastIndex(of: "-") else { return nil }
        let uuidPart = rest[..<dash]
        let indexPart = rest[rest.index(after: dash)...]
        guard !indexPart.isEmpty,
              let batchID = UUID(uuidString: String(uuidPart)),
              let vehicleIndex = Int(indexPart), vehicleIndex >= 0 else { return nil }
        return (batchID, vehicleIndex)
    }
}

/// One batch as history shows it: its sent vehicles in vehicle order.
/// Whether the batch is partial (some vehicles unsent) is decided against
/// the batch's known vehicle count, which lives with the assembly/ledger;
/// this model only reports what the journal proves was sent.
struct BatchHistoryGroup: Equatable {
    struct Member: Equatable {
        let vehicleIndex: Int
        let entry: SentReportEntry
    }
    let batchID: UUID
    let members: [Member] // ascending vehicleIndex
}

/// Groups a sent-report inventory into batches and standalone reports.
/// Pure read model: nothing here writes, and an entry whose stable id does
/// not parse as a batch member is preserved standalone, never dropped.
struct BatchHistory: Equatable {
    let batches: [BatchHistoryGroup]
    let standalone: [SentReportEntry]

    init(entries: [SentReportEntry]) {
        var byBatch: [UUID: [BatchHistoryGroup.Member]] = [:]
        var standalone: [SentReportEntry] = []
        for entry in entries {
            if let membership = BatchNaming.parse(entry.stableId) {
                byBatch[membership.batchID, default: []].append(
                    .init(vehicleIndex: membership.vehicleIndex, entry: entry))
            } else {
                standalone.append(entry)
            }
        }
        // Newest activity first, matching the flat history's ordering.
        batches = byBatch.map { batchID, members in
                BatchHistoryGroup(batchID: batchID,
                                  members: members.sorted { $0.vehicleIndex < $1.vehicleIndex })
            }
            .sorted { Self.newestMs($0) > Self.newestMs($1) }
        self.standalone = standalone
    }

    private static func newestMs(_ group: BatchHistoryGroup) -> Int64 {
        group.members.map { $0.entry.stateWrittenAtMs ?? 0 }.max() ?? 0
    }
}
