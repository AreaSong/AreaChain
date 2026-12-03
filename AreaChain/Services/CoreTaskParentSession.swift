import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable
final class CoreTaskParentSession {
    struct Pending {
        let request: TaskParentRequest
        let expected: TaskParentAssignment
        let changed: Bool
        let submission: CoreCommandSubmission?
    }

    struct RelationshipTicket {
        let assignment: TaskParentAssignment
        fileprivate let owner: RelationshipOwner
    }

    enum RelationshipRefresh: Equatable {
        case updated, failed, superseded
    }

    @MainActor fileprivate struct RelationshipOwner {
        let task: ObjectRef
        let editor: UUID
        let port: UUID

        init(_ task: ObjectRef, session: CoreTaskSession) {
            self.task = task
            editor = session.editorSelectionGeneration
            port = session.documentPortGeneration
        }

        func matches(_ session: CoreTaskSession) -> Bool {
            session.editing?.task == task && session.editorSelectionGeneration == editor &&
                session.documentPortGeneration == port
        }
    }

    private var port: (any TaskParentPersistencePort)?
    private(set) var pending: Pending?
    private(set) var relations: TaskParentRelations?
    private let pageSize = 20
    var isEnabled: Bool { port != nil }

    init(port: (any TaskParentPersistencePort)?) { self.port = port }

    func replacePort(from replacement: any TaskAggregatePersistencePort) throws {
        let parents = replacement as? any TaskParentPersistencePort
        guard !isEnabled || parents != nil else { throw CoreTaskFailure.invalidInput }
        port = parents
        clear()
    }

    func clear() { relations = nil }

    func refresh(_ object: ObjectRef?, session: CoreTaskSession) {
        _ = refreshRelations(object, session: session)
    }

    func refreshAfterHistory(session: CoreTaskSession) -> RelationshipRefresh {
        clear()
        return refreshRelations(session.editing?.task, session: session)
    }

    private func refreshRelations(_ object: ObjectRef?, session: CoreTaskSession) -> RelationshipRefresh {
        guard let port, let object else { clear(); return .updated }
        let owner = RelationshipOwner(object, session: session)
        guard owner.matches(session) else { return .superseded }
        do {
            let page = try port.readTaskRelations(object, limit: pageSize, after: nil)
            try validate(page, owner: object, after: nil, limit: pageSize)
            guard owner.matches(session) else { return .superseded }
            relations = page
            return .updated
        } catch {
            guard owner.matches(session) else { return .superseded }
            clear()
            session.reportFeedback("core.task.parent.readFailed")
            return .failed
        }
    }

    func ticket(for assignment: TaskParentAssignment, session: CoreTaskSession) -> RelationshipTicket {
        .init(assignment: assignment, owner: .init(assignment.child, session: session))
    }

    func matches(_ ticket: RelationshipTicket, session: CoreTaskSession) -> Bool {
        relations?.assignment == ticket.assignment && ticket.owner.matches(session)
    }

    func open(_ target: ObjectRef, from ticket: RelationshipTicket, session: CoreTaskSession) {
        guard matches(ticket, session: session) else { return }
        do {
            let item = try session.readTarget(.definition(target))
            guard matches(ticket, session: session) else { return }
            session.invoke(.open, input: .init(relationshipTicket: ticket, target: item.occurrence.reference, snapshot: item))
        } catch {
            if matches(ticket, session: session) { session.reportFeedback("core.task.parent.readFailed") }
        }
    }

    func loadMore(session: CoreTaskSession) throws {
        guard let port, let original = relations, let cursor = original.next else { throw CoreTaskFailure.invalidInput }
        let ticket = ticket(for: original.assignment, session: session)
        guard matches(ticket, session: session) else { throw CoreTaskFailure.invalidInput }
        do {
            let next = try port.readTaskRelations(cursor.owner, limit: pageSize, after: cursor)
            guard matches(ticket, session: session) else { throw CoreTaskFailure.reportedFailure }
            try validate(next, owner: cursor.owner, after: cursor, limit: pageSize)
            guard next.assignment == original.assignment else { throw CoreTaskFailure.invalidInput }
            relations = .init(assignment: next.assignment, parent: next.parent,
                              children: original.children + next.children, next: next.next, hasRecycledParent: next.hasRecycledParent)
        } catch {
            if matches(ticket, session: session), refreshRelations(cursor.owner, session: session) == .updated {
                session.reportFeedback("core.task.parent.pageChanged")
            }
            throw CoreTaskFailure.reportedFailure
        }
    }

    func change(_ child: ObjectRef, to parent: ObjectRef?, input: CoreTaskActionInput, session: CoreTaskSession) throws {
        guard let port else { throw CoreTaskFailure.invalidInput }
        let submission: CoreCommandSubmission?
        if case .command(_, let submitted) = input.origin { submission = submitted }
        else { submission = input.commandSubmission }
        guard submission.map(session.commandBuffer.matches) ?? true else { throw CoreTaskFailure.invalidInput }
        let baseline = try port.readTaskRelations(child, limit: 1, after: nil)
        try validate(baseline, owner: child, after: nil, limit: 1)
        guard submission.map(session.commandBuffer.matches) ?? true else { throw CoreTaskFailure.invalidInput }
        let changed = baseline.assignment.parent != parent
        let revision = ObjectRevision.fresh()
        let request = TaskParentRequest(reference: .init(library: session.library, invocation: .fresh(), request: .fresh()),
            child: child, parent: parent, context: .init(expectedRevision: baseline.assignment.revision, newRevision: revision),
            childLifecycle: input.snapshot?.definition.lifecycle?.revision,
            parentLifecycle: input.parentLifecycle)
        pending = .init(request: request,
            expected: .init(child: child, parent: parent, revision: changed ? revision : baseline.assignment.revision),
            changed: changed, submission: submission)
        try retry(session: session)
    }

    func retry(session: CoreTaskSession) throws {
        guard let port, let pending else { throw CoreTaskFailure.invalidInput }
        let result: CommitOutcome<TaskParentAssignment>
        do { result = try port.commitTaskParent(pending.request) }
        catch { throw CoreTaskFailure.unresolvedRequest }
        try accept(result, pending: pending, session: session)
    }

    func resolve(session: CoreTaskSession) throws {
        guard let port, let pending else { throw CoreTaskFailure.invalidInput }
        let result: CommitOutcome<TaskParentAssignment>?
        do { result = try port.resolveTaskParent(pending.request.reference) }
        catch { throw CoreTaskFailure.unresolvedRequest }
        guard let result else { session.reportFeedback("core.tasks.notRecorded"); return }
        try accept(result, pending: pending, session: session)
    }

    private func accept(_ result: CommitOutcome<TaskParentAssignment>, pending: Pending, session: CoreTaskSession) throws {
        let outcome: (CommitRequestRef, TaskParentAssignment, Bool)
        switch result {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            outcome = (receipt.request, receipt.output, true)
        case .noChange(let receipt):
            outcome = (receipt.request, receipt.output, false)
        case .rejected(let reason):
            self.pending = nil
            session.reportFeedback(reason == .invalidInput ? "core.task.parent.invalid" : "core.tasks.conflict")
            throw CoreTaskFailure.rejected
        case .indeterminate: throw CoreTaskFailure.unresolvedRequest
        }
        guard outcome.0 == pending.request.reference, outcome.1 == pending.expected,
              outcome.2 == pending.changed else { throw CoreTaskFailure.unresolvedRequest }
        self.pending = nil
        if let input = pending.submission { session.commandBuffer.acknowledge(input) }
        let refreshed = refreshRelations(session.editing?.task, session: session)
        session.reportFeedback(refreshed == .failed ? "core.tasks.savedRefreshFailed" : "core.task.parent.saved")
    }

    private func validate(_ page: TaskParentRelations, owner: ObjectRef, after: TaskChildrenCursor?, limit: Int) throws {
        let scope = LibraryScope(library: owner.library)
        let children = page.children.map(\.reference.object)
        guard page.assignment.child == owner,
              page.hasRecycledParent ? (page.assignment.parent != nil && page.parent == nil) :
                  (page.assignment.parent == page.parent?.reference.object),
              page.parent?.kind != .repeating, page.assignment.parent != owner,
              children.count <= limit, children.count == Set(children).count, !children.contains(owner),
              page.assignment.parent.map({ !children.contains($0) }) ?? true,
              page.children.allSatisfy({ $0.kind == .oneTime && !$0.isRecycled }),
              after.map({ $0.revision == page.assignment.revision }) ?? true else { throw CoreTaskFailure.invalidInput }
        if let parent = page.assignment.parent { try scope.validate(parent) }
        for child in children { try scope.validate(child) }
        let keys = children.map { $0.object.rawValue.uuidString }
        guard keys == keys.sorted(), after.map({ cursor in
            keys.allSatisfy { $0 > cursor.after.rawValue.uuidString }
        }) ?? true else { throw CoreTaskFailure.invalidInput }
        if let next = page.next {
            guard children.count == limit, next.owner == owner, next.revision == page.assignment.revision,
                  next.after == children.last?.object else {
                throw CoreTaskFailure.invalidInput
            }
        }
    }
}
