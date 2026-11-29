import ApplicationCore
import CoreContracts
import GRDB

extension TemporaryTaskStore: RecordRecyclingPort {
    public func readRecycledRecordTarget(_ lookup: RecordTargetLookup) throws -> RecordAggregateSnapshot {
        try recordRecyclingStore.read(lookup)
    }

    public func listRecycledRecords(limit: Int, after: RecycledRecordCursor?) throws -> RecycledRecordPage {
        try recordRecyclingStore.page(limit: limit, after: after)
    }
}

struct RecordRecyclingStore {
    let store: TemporaryTaskStore
    let queue: DatabaseQueue

    func read(_ lookup: RecordTargetLookup) throws -> RecordAggregateSnapshot {
        do { return try queue.read { db in
            try store.validateAggregateRead(db)
            return try store.recordTarget(lookup, recycled: true, in: db)
        } } catch { throw TemporaryTaskStore.mapped(error) }
    }

    func page(limit: Int, after: RecycledRecordCursor?) throws -> RecycledRecordPage {
        do { return try queue.read { db in
            let stamp = try store.listReadStamp(in: db)
            if let after, after.stamp != stamp { throw RecordDayQueryError.staleCursor }
            try store.validateAggregateRead(db)
            let page = try store.recordPage(limit: limit, after: after?.after, recycled: true, in: db)
            guard try store.listReadStamp(in: db) == stamp else { throw RecordDayQueryError.staleCursor }
            return .init(items: page.items, next: page.next.map { .init(after: $0, stamp: stamp) })
        } } catch { throw TemporaryTaskStore.mapped(error) }
    }
}
