import ApplicationCore
import CoreContracts
import Domain
import GRDB

struct TagJournalProjection {
    private struct Pair: Hashable {
        let tag: ObjectRef
        let member: ObjectRef
    }

    private var tags: [ObjectRef: LibraryTag] = [:]
    private var keys: [String: ObjectRef] = [:]
    private var memberships: [Pair: TagMembership] = [:]
    private var revisions = Set<ObjectRevisionRef>()
    private var relationRevisions: [RelationID: Set<ObjectRevision>] = [:]

    static func read(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation? = nil) throws -> Self {
        var value = Self()
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM requests WHERE kind='tag' ORDER BY rowid")
        while let row = try cursor.next() {
            try cancellation?.check()
            let record = try TagRequestRecord(row, scope: scope)
            if case .membership(let edit) = record.request.mutation {
                let member = edit.proposed.member
                let kind = try String.fetchOne(db, sql: "SELECT kind FROM objects WHERE library=? AND object=?",
                    arguments: TagRows.objectKey(member.object))
                guard kind == member.kind.rawValue else { throw TaskPersistenceError.corruptRecord }
            }
            let projected = try value.apply(record.request.mutation)
            guard projected.baseline == record.baseline, projected.output == record.output else { throw TaskPersistenceError.corruptRecord }
        }
        return value
    }

    mutating func apply(_ mutation: TagMutation) throws -> (baseline: TagStoredValue?, output: TagStoredValue) {
        let tag = mutation.tag
        let pair: Pair?
        if case .membership(let edit) = mutation { pair = .init(tag: tag, member: edit.proposed.member.object) }
        else { pair = nil }
        let baseline = tags[tag].map { TagStoredValue(tag: $0, membership: pair.flatMap { memberships[$0] }) }
        let output = try TagPreparation.apply(mutation, to: baseline)
        guard output != baseline else { return (baseline, output) }
        if let pair, let membership = output.membership {
            if memberships[pair] == nil, relationRevisions[membership.id] != nil { throw LibraryTagError.staleRevision }
            guard relationRevisions[membership.id, default: []].insert(membership.revision).inserted else {
                throw LibraryTagError.staleRevision
            }
            memberships[pair] = membership
        } else {
            if !output.tag.isRecycled, let existing = keys[output.tag.key], existing != tag { throw LibraryTagError.nameTaken }
            guard revisions.insert(output.tag.reference).inserted else { throw LibraryTagError.staleRevision }
            if let baseline, !baseline.tag.isRecycled { keys.removeValue(forKey: baseline.tag.key) }
            if !output.tag.isRecycled { keys[output.tag.key] = tag }
            tags[tag] = output.tag
        }
        return (baseline, output)
    }

    func verifyHeads(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let tagRows = try Row.fetchCursor(db, sql: "SELECT * FROM tags")
        var seen = Set<ObjectRef>()
        while let row = try tagRows.next() {
            try cancellation?.check()
            let value = try TagRows.tag(row, scope: scope)
            let object = value.reference.object
            guard tags[object] == value, seen.insert(object).inserted, try !TagRows.reservesObject(object, in: db) else {
                throw TaskPersistenceError.corruptRecord
            }
        }
        guard seen.count == tags.count else { throw TaskPersistenceError.corruptRecord }
        let edgeRows = try Row.fetchCursor(db, sql: "SELECT * FROM tag_memberships")
        var edges = Set<Pair>()
        while let row = try edgeRows.next() {
            try cancellation?.check()
            let value = try TagRows.membership(row, scope: scope)
            let pair = Pair(tag: value.tag, member: value.member.object)
            guard memberships[pair] == value, edges.insert(pair).inserted else { throw TaskPersistenceError.corruptRecord }
        }
        guard edges.count == memberships.count else { throw TaskPersistenceError.corruptRecord }
    }
}
