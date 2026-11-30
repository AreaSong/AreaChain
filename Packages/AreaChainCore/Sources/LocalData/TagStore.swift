import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

struct TagStore: Sendable {
    let store: TemporaryTaskStore
    let queue: DatabaseQueue
    let audit: WriteAuditState
    private var scope: LibraryScope { store.scope }
    private var library: String { scope.library.rawValue.uuidString }

    func read(_ target: TagLookup) throws -> LibraryTag? {
        try reading { db in
            switch target {
            case .reference(let ref): return try tag(ref, in: db)
            case .name(let name), .recycledName(let name):
                let recycled: Bool
                if case .recycledName = target { recycled = true } else { recycled = false }
                return try findName(name, recycled: recycled, in: db)
            }
        }
    }

    func findName(_ name: String, recycled: Bool = false, in db: Database) throws -> LibraryTag? {
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM tags WHERE library=? AND name_key=? AND recycled=? LIMIT 2",
            arguments: [library, LibraryTag.key(for: name), recycled])
        guard rows.count <= 1 else { throw TaskTargetLookupError.ambiguousName }
        return try rows.first.map { try TagRows.tag($0, scope: scope) }
    }

    private func tag(_ ref: ObjectRef, in db: Database) throws -> LibraryTag? {
        try scope.validate(ref)
        let row = try Row.fetchOne(db, sql: "SELECT * FROM tags WHERE library=? AND object=?", arguments: TagRows.objectKey(ref))
        return try row.map { try TagRows.tag($0, scope: scope) }
    }

    func list(_ member: TagMemberRef?, recycled: Bool = false, limit: Int, after: TagCursor?) throws -> TagPage {
        let lane = member.map(TagCursor.Scope.member) ?? .catalog(scope.library, recycled: recycled)
        let afterID = try position(limit, after: after, scope: lane)
        return try reading { db in
            let rows: [Row]
            if let member {
                guard try memberView(member, in: db) != nil else { throw LibraryTagError.unavailable }
                rows = try Row.fetchAll(db, sql: """
                    SELECT t.*,m.relation,m.revision AS relation_revision
                    FROM tags t JOIN tag_memberships m ON t.library=m.library AND t.object=m.tag
                    WHERE t.library=? AND m.member=? AND m.linked=1 AND t.recycled=0 AND t.object>? ORDER BY t.object LIMIT ?
                    """, arguments: TagRows.objectKey(member.object) + [afterID, limit + 1])
            } else {
                rows = try Row.fetchAll(db, sql: "SELECT * FROM tags WHERE library=? AND recycled=? AND object>? ORDER BY object LIMIT ?",
                    arguments: [library, recycled, afterID, limit + 1])
            }
            let selected = rows.prefix(limit)
            let items = try selected.map { try TagRows.tag($0, scope: scope) }
            let edges = try member.map { member in
                try zip(selected, items).map { row, tag in
                    try TagMembership(tag: tag.reference.object, member: member, id: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["relation"])),
                        revision: .init(rawValue: ParentTopologyHistory.canonicalUUID(row["relation_revision"])), isLinked: true)
                }
            } ?? []
            let next: TagCursor? = rows.count > limit ? items.last.map { .init(scope: lane, after: $0.reference.object.object) } : nil
            return .init(items: items, next: next, memberships: edges)
        }
    }

    func members(_ reference: ObjectRef, limit: Int, after: TagCursor?) throws -> TagMemberPage {
        let lane = TagCursor.Scope.tag(reference), afterID = try position(limit, after: after, scope: lane)
        return try reading { db in
            guard let tag = try tag(reference, in: db), !tag.isRecycled else { throw LibraryTagError.unavailable }
            let rows = try Row.fetchCursor(db, sql: """
                SELECT m.* FROM tag_memberships m LEFT JOIN bookmarks b ON b.library=m.library AND b.object=m.member
                LEFT JOIN collections c ON c.library=m.library AND c.object=m.member
                LEFT JOIN records r ON r.library=m.library AND r.object=m.member
                LEFT JOIN tasks a ON a.library=m.library AND a.object=m.member
                LEFT JOIN resources f ON f.library=m.library AND f.object=m.member
                WHERE m.library=? AND m.tag=? AND m.member>? AND m.linked=1
                  AND (m.member_kind!='bookmark' OR b.recycled=0) AND (m.member_kind!='collection' OR c.deleted=0)
                  AND (m.member_kind!='record' OR r.recycled=0) AND (m.member_kind!='resource' OR f.recycled=0)
                  AND (m.member_kind!='task' OR a.recycled=0)
                ORDER BY m.member LIMIT ?
                """, arguments: TagRows.objectKey(reference) + [afterID, limit + 1])
            var values: [TagMember] = []
            while let row = try rows.next() {
                let edge = try TagRows.membership(row, scope: scope)
                guard let view = try memberView(edge.member, in: db) else { throw TaskPersistenceError.corruptRecord }
                values.append(.init(relationship: edge, object: view.reference, title: view.title))
            }
            let page = Array(values.prefix(limit))
            return .init(tag: tag, items: page, next: values.count > limit ? page.last.map { .init(scope: lane, after: $0.object.object.object) } : nil)
        }
    }

    func membership(_ tagRef: ObjectRef, member: TagMemberRef) throws -> TagMembership? {
        try reading { db in
            guard let tag = try tag(tagRef, in: db), !tag.isRecycled, try memberView(member, in: db) != nil else {
                throw LibraryTagError.unavailable
            }
            return try edge(on: tagRef, member: member, in: db)
        }
    }

    func taggedMember(_ tagRef: ObjectRevisionRef, member: TagMemberRef) throws -> TagMember? {
        try reading { db in
            guard let tag = try tag(tagRef.object, in: db), tag.reference == tagRef, !tag.isRecycled,
                  let relation = try edge(on: tagRef.object, member: member, in: db), relation.isLinked,
                  relation.member == member, let view = try memberView(member, in: db) else { return nil }
            return .init(relationship: relation, object: view.reference, title: view.title)
        }
    }

    private func edge(on tag: ObjectRef, member: TagMemberRef, in db: Database) throws -> TagMembership? {
        let row = try Row.fetchOne(db, sql: "SELECT * FROM tag_memberships WHERE library=? AND tag=? AND member=?",
            arguments: TagRows.membershipKey(tag, member))
        return try row.map { try TagRows.membership($0, scope: scope) }
    }

    func taskDefinition(name: String) throws -> ObjectRef? {
        try reading { try store.uniqueDefinition(named: name, in: $0)?.reference.object }
    }

    private func reading<Value>(_ operation: (Database) throws -> Value) throws -> Value {
        try queue.read { db in
            try store.validateAggregateRead(db)
            return try operation(db)
        }
    }

    private func position(_ limit: Int, after: TagCursor?, scope: TagCursor.Scope) throws -> String {
        guard (1...200).contains(limit), after.map({ $0.scope == scope }) ?? true else { throw LibraryTagError.invalidPage }
        return after?.after.rawValue.uuidString ?? ""
    }

    private func memberView(_ member: TagMemberRef, in db: Database) throws -> (reference: ObjectRevisionRef, title: String?)? {
        try scope.validate(member.object)
        return try store.tagMemberProjection(member, in: db)
    }

    func resolve(_ ref: CommitRequestRef) throws -> CommitOutcome<TagStoredValue>? {
        guard ref.library == scope.library else { return .rejected(.scopeMismatch) }
        return try reading { db in
            if let kind = try LocalRequestLedger.kind(ref, in: db), kind != .tag { return .rejected(.requestIdentityMismatch) }
            return try TagRequestRecord.read(ref, in: db, scope: scope)?.outcome
        }
    }

    func commit(_ request: LocalTagRequest) throws -> CommitOutcome<TagStoredValue> {
        let ref = request.reference
        guard ref.library == scope.library, request.mutation.tag.library == scope.library else { return .rejected(.scopeMismatch) }
        if case .membership(let edit) = request.mutation,
           edit.proposed.member.object.library != scope.library || edit.proposed.tag.library != scope.library { return .rejected(.scopeMismatch) }
        return try queue.writeWithoutTransaction { db in
            audit.invalidate()
            var attempted = false, outcome: CommitOutcome<TagStoredValue>?
            do {
                try db.inTransaction(.immediate) {
                    try store.validateAggregateRead(db)
                    outcome = try apply(request, in: db)
                    if case .rejected = outcome { return .rollback }
                    try store.validateAggregateRead(db)
                    attempted = true
                    return .commit
                }
                guard let outcome else { throw TaskPersistenceError.corruptRecord }
                return outcome
            } catch {
                if attempted || db.isInsideTransaction { return .indeterminate(ref) }
                if let failure = error as? LifecycleEffectFailure { return .rejected(failure.rejection) }
                if let error = error as? LibraryTagError {
                    switch error {
                    case .invalidName, .nameTaken: return .rejected(.invalidInput)
                    case .staleRevision: return .rejected(.expectedStateMismatch)
                    case .unavailable: return .rejected(.referenceUnavailable)
                    case .invalidPage: return .rejected(.invalidInput)
                    }
                }
                throw TemporaryTaskStore.mapped(error)
            }
        }
    }

    func apply(_ request: LocalTagRequest, in db: Database) throws -> CommitOutcome<TagStoredValue> {
        let ref = request.reference
        if let kind = try LocalRequestLedger.kind(ref, in: db), kind != .tag { return .rejected(.requestIdentityMismatch) }
        let encoded = try TagCoding.encode(request)
        if let saved = try TagRequestRecord.read(ref, in: db, scope: scope) {
            return try TagCoding.encode(saved.request) == encoded ? saved.outcome : .rejected(.requestIdentityMismatch)
        }
        _ = try LifecycleEffect.tag(request.mutation)
        if case .membership(let edit) = request.mutation, try memberView(edit.proposed.member, in: db) == nil {
            return .rejected(.referenceUnavailable)
        }
        if case .create(let tag) = request.mutation {
            let object = tag.reference.object
            if try TagRows.reservesObject(object, in: db) { return .rejected(.requestIdentityMismatch) }
            if try store.objectKind(object, in: db) != nil { return .rejected(.expectedStateMismatch) }
        }
        var projection = try TagJournalProjection.read(db, scope: scope)
        let change = try projection.apply(request.mutation)
        let commit = change.baseline == change.output ? nil : CommitID.fresh()
        if commit != nil { try write(change.output, baseline: change.baseline, mutation: request.mutation, in: db) }
        try db.execute(sql: "INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id) VALUES (?,?,?,'tag',?,?,?,?)",
            arguments: BookmarkOfflineRows.key(ref) + [encoded, try change.baseline.map(TagCoding.encode(_:)), try TagCoding.encode(change.output),
                commit?.rawValue.uuidString])
        try BusinessEffectLedger.recordRequest(ref, kind: .tag, commit: commit, lifecycle: LifecycleEffect.tag(request.mutation), in: db)
        if let commit { return .committed(.init(request: ref, commit: commit, output: change.output)) }
        return .noChange(.init(request: ref, output: change.output))
    }

    private func write(_ output: TagStoredValue, baseline: TagStoredValue?, mutation: TagMutation, in db: Database) throws {
        let tag = output.tag, key = TagRows.objectKey(tag.reference.object)
        switch mutation {
        case .create:
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'tag')", arguments: key)
            try db.execute(sql: "INSERT INTO tags(library,object,revision,name,name_key,recycled,active_key) VALUES (?,?,?,?,?,0,?)",
                arguments: key + [tag.reference.revision.rawValue.uuidString, tag.name, tag.key, tag.key])
        case .rename, .lifecycle:
            try db.execute(sql: "UPDATE tags SET revision=?,name=?,name_key=?,recycled=?,active_key=? WHERE library=? AND object=?",
                arguments: [tag.reference.revision.rawValue.uuidString, tag.name, tag.key, tag.isRecycled, tag.isRecycled ? nil : tag.key] + key)
        case .membership:
            guard let edge = output.membership else { throw TaskPersistenceError.corruptRecord }
            let key = TagRows.membershipKey(edge.tag, edge.member)
            if baseline?.membership == nil {
                try db.execute(sql: "INSERT INTO tag_memberships(library,tag,member,member_kind,relation,revision,linked) VALUES (?,?,?,?,?,?,?)",
                    arguments: key + [edge.member.kind.rawValue, edge.id.rawValue.uuidString, edge.revision.rawValue.uuidString, edge.isLinked])
            } else {
                try db.execute(sql: "UPDATE tag_memberships SET revision=?,linked=? WHERE library=? AND tag=? AND member=?",
                    arguments: [edge.revision.rawValue.uuidString, edge.isLinked] + key)
            }
        }
        guard db.changesCount == 1 else { throw TaskPersistenceError.corruptRecord }
    }
}

extension TemporaryTaskStore: TagPersistencePort {
    public func readTag(_ target: TagLookup) throws -> LibraryTag? { try tagStore.read(target) }
    public func listTags(recycled: Bool, limit: Int, after: TagCursor?) throws -> TagPage {
        try tagStore.list(nil, recycled: recycled, limit: limit, after: after)
    }
    public func tags(on member: TagMemberRef, limit: Int, after: TagCursor?) throws -> TagPage { try tagStore.list(member, limit: limit, after: after) }
    public func tagMembers(_ tag: ObjectRef, limit: Int, after: TagCursor?) throws -> TagMemberPage {
        try tagStore.members(tag, limit: limit, after: after)
    }
    public func readTagMembership(_ tag: ObjectRef, member: TagMemberRef) throws -> TagMembership? {
        try tagStore.membership(tag, member: member)
    }
    public func readTaggedMember(_ tag: ObjectRevisionRef, member: TagMemberRef) throws -> TagMember? {
        try tagStore.taggedMember(tag, member: member)
    }
    public func readTagTaskDefinition(name: String) throws -> ObjectRef? { try tagStore.taskDefinition(name: name) }
    public func commitTag(_ request: LocalTagRequest) throws -> CommitOutcome<TagStoredValue> { try tagStore.commit(request) }
    public func resolveTag(_ reference: CommitRequestRef) throws -> CommitOutcome<TagStoredValue>? { try tagStore.resolve(reference) }
}
