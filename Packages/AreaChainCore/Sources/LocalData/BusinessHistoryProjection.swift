import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

/// 由事实重建当前分支。每个对象的当前物理头只从依次核验过的写入推进。
struct BusinessHistoryProjection {
    private var events: [BusinessHistoryEvent] = []
    private var undo: [BusinessHistoryEvent] = []
    private var redo: [BusinessHistoryEvent] = []
    private var heads: [ObjectRef: ManualCollectionSnapshot] = [:]
    private var renames: [Int64: CollectionRequestRecord] = [:]

    var count: Int { events.count }
    var snapshot: BusinessHistorySnapshot {
        .init(events: Array(events.suffix(1000).reversed()), total: events.count, undo: available(.undo), redo: available(.redo))
    }

    func validateCollectionHeads(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let rows = try Row.fetchCursor(db, sql: "SELECT payload FROM collections WHERE library=?",
            arguments: [scope.library.rawValue.uuidString])
        var remaining = heads
        while let row = try rows.next() {
            try cancellation?.check()
            let value = try CollectionSnapshotCoding.snapshot(from: row["payload"])
            guard remaining.removeValue(forKey: value.reference.object) == value else { throw TaskPersistenceError.corruptRecord }
        }
        guard remaining.isEmpty else { throw TaskPersistenceError.corruptRecord }
    }

    func appendable(_ command: BusinessHistoryCommand) throws -> (current: ManualCollectionSnapshot, request: LocalCollectionRequest) {
        guard case .ready(let candidate) = available(command.direction), candidate == command.candidate,
              let original = renames[candidate.source], let baseline = original.baseline,
              let current = heads[candidate.current.object], current.reference == candidate.current else {
            throw CollectionValidation.staleRevision
        }
        let expected = command.direction == .undo ? original.output : baseline
        let target = command.direction == .undo ? baseline : original.output
        guard Self.sameContent(current, expected), command.newRevision != current.reference.revision else {
            throw CollectionValidation.staleRevision
        }
        let changed = try ManualCollectionSnapshot(reference: .init(object: current.reference.object, revision: command.newRevision),
            title: target.title, createdAt: current.createdAt, modifiedAt: max(command.time, current.modifiedAt),
            protection: current.protection, isDeleted: current.isDeleted, members: current.members)
        return (current, .init(reference: command.reference, mutation: .replace(changed, expectedRevision: current.reference.revision)))
    }

    mutating func append(_ fact: BusinessEffectRecord, collection: CollectionRequestRecord?) throws {
        let event = fact.event(collection: collection)
        guard event.id == (events.last?.id ?? 0) + 1 else { throw TaskPersistenceError.corruptRecord }
        if let command = fact.command {
            let expected = try appendable(command)
            guard let collection, collection.request == expected.request, collection.baseline == expected.current,
                  Self.isRename(collection) else { throw TaskPersistenceError.corruptRecord }
            if command.direction == .undo, let original = undo.popLast() { redo.append(original) }
            else if command.direction == .redo, let original = redo.popLast() { undo.append(original) }
            else { throw TaskPersistenceError.corruptRecord }
        } else {
            if let collection {
                guard collection.baseline == heads[collection.output.reference.object],
                      (event.kind == .collectionRename) == Self.isRename(collection) else { throw TaskPersistenceError.corruptRecord }
                if event.kind == .collectionRename { renames[event.id] = collection }
            }
            undo.append(event)
            redo.removeAll()
        }
        if let collection { heads[collection.output.reference.object] = collection.output }
        events.append(event)
    }

    static func isRename(_ record: CollectionRequestRecord) -> Bool {
        guard case .replace = record.request.mutation, let before = record.baseline, !before.isDeleted else { return false }
        let after = record.output
        return sameFields(before, after) && !before.title.utf8.elementsEqual(after.title.utf8)
    }

    private func available(_ direction: BusinessHistoryDirection) -> BusinessHistoryAvailability {
        guard let top = direction == .undo ? undo.last : redo.last else { return .empty }
        guard top.kind == .collectionRename, let object = top.object, let current = heads[object] else { return .blocked(top) }
        return .ready(.init(head: events.last?.id ?? 0, source: top.id, current: current.reference))
    }

    private static func sameContent(_ left: ManualCollectionSnapshot, _ right: ManualCollectionSnapshot) -> Bool {
        sameFields(left, right) && left.title.utf8.elementsEqual(right.title.utf8)
    }

    private static func sameFields(_ left: ManualCollectionSnapshot, _ right: ManualCollectionSnapshot) -> Bool {
        left.reference.object == right.reference.object && left.createdAt == right.createdAt && left.members == right.members &&
            left.isDeleted == right.isDeleted && left.protection == right.protection
    }
}
