import ApplicationCore
import CoreContracts
import Domain
import GRDB

extension TagRows {
    static func requireActive(_ tag: ObjectRef, in db: Database, scope: LibraryScope) throws {
        try scope.validate(tag)
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM tags WHERE library=? AND object=?", arguments: objectKey(tag)),
              try !self.tag(row, scope: scope).isRecycled else { throw ContentSearchError.unavailableTag }
    }
}

struct TaskListReadPredicate {
    let filter: TaskListFilter

    init(_ filter: TaskListFilter, in db: Database, scope: LibraryScope) throws {
        if case .direct(let tag) = filter.tags { try TagRows.requireActive(tag, in: db, scope: scope) }
        self.filter = filter
    }

    func matches(_ definition: TaskDefinition, reminders: Bool, in db: Database) throws -> Bool {
        guard filter.matchesReminders(reminders) else { return false }
        return try matchesDefinition(definition, in: db)
    }

    func matchesDefinition(_ definition: TaskDefinition, in db: Database) throws -> Bool {
        guard filter.matchesPriority(of: definition) else { return false }
        let member = definition.reference.object
        switch filter.tags {
        case .any:
            return true
        case .direct(let tag):
            return try Row.fetchOne(db, sql: """
                SELECT 1 FROM tag_memberships WHERE library=? AND member=? AND tag=? AND member_kind='task' AND linked=1
                """, arguments: TagRows.objectKey(member) + [tag.object.rawValue.uuidString]) != nil
        case .untagged:
            return try Row.fetchOne(db, sql: """
                SELECT 1 FROM tag_memberships m JOIN tags t ON t.library=m.library AND t.object=m.tag
                WHERE m.library=? AND m.member=? AND m.member_kind='task' AND m.linked=1 AND t.recycled=0 LIMIT 1
                """, arguments: TagRows.objectKey(member)) == nil
        }
    }
}

extension TemporaryTaskStore: TaskListFilterPersistencePort {
    public func listFilteredTasks(_ query: FilteredTaskListQuery, limit: Int, after: FilteredTaskListCursor?,
                                  cancellation: ContentSearchCancellation) throws -> FilteredTaskListPage {
        try taskDefinitionStore.queue.read { db in
            try filteredTaskPage(query, limit: limit, after: after, cancellation: cancellation, in: db)
        }
    }

    public func listTaskPlans(in query: OccurrencePlanRange, filter: TaskListFilter, limit: Int, after: TaskPlanRangeCursor?,
                              cancellation: ContentSearchCancellation) throws -> TaskPlanRangePage {
        try taskRecurrenceStore.planPage(query, filter: filter, limit: limit, after: after, cancellation: cancellation)
    }

    public func listTaskAttention(_ query: TaskAttentionQuery, filter: TaskListFilter, limit: Int, after: TaskAttentionCursor?,
                                  cancellation: ContentSearchCancellation) throws -> TaskAttentionPage {
        try taskRecurrenceStore.attentionPage(query, filter: filter, limit: limit, after: after, cancellation: cancellation)
    }

    public func verifyTaskListFilter(_ evidence: TaskListFilterEvidence) throws {
        guard evidence.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        try taskDefinitionStore.queue.read { db in
            guard evidence.stamp == (try listReadStamp(in: db)) else { throw TaskPlanDayQueryError.staleCursor }
        }
    }
}

extension TemporaryTaskStore {
    func qualifyTaskFilterCommit(_ selection: TaskListFilterSelection, request: LocalTaskRequest, in db: Database) throws {
        guard let recurring = request.mutation.recurrenceSelection else {
            return try qualifyOneTimeTaskFilter(selection, in: db)
        }
        try qualifyDerivedTaskFilter(selection, derived: recurring, in: db)
    }

    func qualifyOneTimeTaskFilter(_ selection: TaskListFilterSelection, in db: Database) throws {
        _ = try qualifiedRecordedTaskFilter(selection, in: db)
    }

    func qualifyFilteredDefinitionPriority(_ selection: TaskListFilterSelection, derived: TaskRecurrenceSelection?, in db: Database) throws {
        if let derived {
            try qualifyDerivedTaskFilter(selection, derived: derived, in: db)
        } else {
            let item = try qualifiedRecordedTaskFilter(selection, in: db)
            guard item.definition.kind == .repeating, item.occurrence.isProtectedFromRecurrenceChanges,
                  [.pending, .inProgress].contains(item.occurrence.state) else {
                throw TaskPersistenceError.staleRevision
            }
        }
    }

    private func qualifyDerivedTaskFilter(_ selection: TaskListFilterSelection, derived: TaskRecurrenceSelection,
                                           in db: Database) throws {
        let predicate = try taskSelectionPredicate(selection, in: db)
        let definition = try validateRecurrenceSelection(derived, in: db).definition
        guard try predicate.matches(definition, reminders: false, in: db) else { throw TaskPersistenceError.staleRevision }
    }

    private func qualifiedRecordedTaskFilter(_ selection: TaskListFilterSelection, in db: Database) throws -> TaskAggregateSnapshot {
        let predicate = try taskSelectionPredicate(selection, in: db)
        guard let actual = try aggregate(selection.reference, in: db), !actual.definition.isRecycled,
              try predicate.matches(actual.definition, reminders: !actual.occurrence.timing.reminders.isEmpty, in: db) else {
            throw TaskPersistenceError.staleRevision
        }
        return actual
    }

    private func taskSelectionPredicate(_ selection: TaskListFilterSelection, in db: Database) throws -> TaskListReadPredicate {
        let evidence = selection.evidence
        guard evidence.stamp == (try listReadStamp(in: db)) else { throw TaskPersistenceError.staleRevision }
        return try TaskListReadPredicate(evidence.filter, in: db, scope: scope)
    }
}
