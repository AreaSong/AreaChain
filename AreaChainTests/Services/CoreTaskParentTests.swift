import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskParentTests {
    @Test func ordinaryWorkspaceMovesCompletedChildrenAndReopensTheirRelationships() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture()
        let host = fixture.makeSession(withSource: false)
        let workspace = try await open(host, create: true)
        let submit = OrdinaryLibraryWorkspaceFixture.submit
        #expect(submit("/task create Child --deadline-at 2026-11-22T20:00:00Z", host))
        #expect(submit("/task create First", host))
        #expect(submit("/task create Second", host))
        let child = try workspace.tasks.readTarget(.name("Child"))
        #expect(submit("/task open Child", host))
        #expect(submit("/task parent Child --parent First", host))
        #expect(workspace.tasks.taskParents.relations?.parent?.title == "First")
        #expect(submit("/task complete First", host))
        #expect(try workspace.tasks.readTarget(.name("Child")) == child)
        #expect(submit("/task complete Child", host))
        let completed = try workspace.tasks.readTarget(.name("Child"))
        #expect(completed.occurrence.state == .completed && completed.occurrence.timing == child.occurrence.timing)
        #expect(submit("/事项 设父项 Child --parent Second", host))
        let moved = try #require(workspace.tasks.taskParents.relations?.assignment)
        #expect(submit("/task parent Child --parent Second", host))
        #expect(workspace.tasks.taskParents.relations?.assignment == moved)
        #expect(try workspace.tasks.readTarget(.name("Child")) == completed)
        #expect(submit("/library close", host))

        let fresh = fixture.makeSession(withSource: false)
        let reopened = try await open(fresh, create: false)
        #expect(submit("/task open Second", fresh))
        #expect(reopened.tasks.taskParents.relations?.children == [child.definition])
        let reopenedAssignment = try #require(reopened.tasks.taskParents.relations?.assignment)
        let ticket = reopened.tasks.taskParents.ticket(for: reopenedAssignment, session: reopened.tasks)
        reopened.tasks.taskParents.open(child.definition.reference.object, from: ticket, session: reopened.tasks)
        #expect(reopened.tasks.activeEditDraft?.baseline == completed)
        #expect(reopened.tasks.taskParents.relations?.assignment == moved)
        #expect(submit("/task unparent Child", fresh))
        #expect(reopened.tasks.taskParents.relations?.assignment.parent == nil)
        #expect(submit("/library close", fresh))
        let final = fixture.makeSession(withSource: false)
        let detached = try await open(final, create: false)
        #expect(submit("/task open Child", final))
        #expect(detached.tasks.taskParents.relations?.assignment.parent == nil)
        #expect(detached.tasks.activeEditDraft?.baseline == completed)
        #expect(submit("/library close", final))
    }

    @Test(arguments: [false, true])
    func unresolvedRelationshipBlocksWritesAndCloseAndOldReceiptReadsCurrentWithoutOverwritingDraft(reconnect: Bool) throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let child = try f.seed("Child"), parent = try f.seed("First"), second = try f.seed("Second")
        let fault = ParentReplyLossPort(f.store)
        let session = CoreTaskSession(port: f.port, library: f.library, taskParentPort: fault)
        session.beginEditing(child)
        session.activeEditDraft?.title = "Later unsaved title"
        let original = "/task parent Child --parent First"
        session.commandDraft = original
        #expect(!session.submitCommand() && session.commandDraft == original)
        let pending = try #require(session.taskParents.pending?.request)
        #expect(session.hasPendingWrite && !session.prepareToClose())
        #expect(!session.invoke(.complete, input: .init(target: parent.occurrence.reference)))
        #expect(try f.store.readTask(parent.occurrence.reference) == parent)
        let assigned = try f.store.readTaskRelations(child.definition.reference.object, limit: 5)
        let other = TaskParentRequest(reference: f.request(), child: child.definition.reference.object,
                                      parent: second.definition.reference.object,
            context: .init(expectedRevision: assigned.assignment.revision, newRevision: .fresh()))
        guard case .committed = try f.store.commitTaskParent(other) else { throw CoreTaskFailure.reportedFailure }
        session.commandDraft = "Keep the text typed after the original request"
        if reconnect {
            let successor = try TemporaryTaskStore(temporaryRoot: f.root, scope: .init(library: f.library))
            defer { try? successor.close() }
            session.installReconnect {
                try f.store.close()
                return successor
            }
            #expect(session.invoke(.reconnect))
            #expect(session.taskParents.pending?.request == pending)
            #expect(session.invoke(.resolve))
            #expect(fault.requests == [pending])
        } else {
            #expect(session.invoke(.retry))
            #expect(fault.requests == [pending, pending])
        }
        #expect(!session.hasPendingWrite && session.taskParents.relations?.parent == second.definition)
        #expect(session.activeEditDraft?.title == "Later unsaved title" && session.activeEditDraft?.baseline == child)
        #expect(session.commandDraft == "Keep the text typed after the original request")
    }

    @Test func commandRetypingDuringTargetLookupKeepsItsNewInputGeneration() throws {
        let f = try CoreTaskSessionFixture(withTaskParents: true); defer { f.close() }
        let child = try f.seed("Child")
        _ = try f.seed("Parent")
        let source = "/task parent Child --parent Parent"
        f.session.commandDraft = source
        f.port.afterNextTargetRead { f.session.commandDraft = source }
        #expect(!f.session.submitCommand() && f.session.commandDraft == source)
        #expect(try f.store.readTaskRelations(child.definition.reference.object, limit: 1).assignment.parent == nil)
        #expect(f.session.submitCommand() && f.session.commandDraft.isEmpty)
        f.session.beginEditing(child)
        #expect(f.session.taskParents.relations?.parent?.title == "Parent")
        #expect(f.session.invoke(.draftDiscard, input: .init(target: child.occurrence.reference)))
        #expect(f.session.taskParents.relations == nil)
    }

    @Test func bothCurrentTargetsUseTheSameCapturedEditorDuringAuthorityReads() throws {
        let f = try CoreTaskSessionFixture(withTaskParents: true); defer { f.close() }
        let first = try f.seed("First"), other = try f.seed("Second")
        f.session.beginEditing(first)
        let source = "/task parent @current --parent @current"
        f.session.commandDraft = source
        f.port.afterNextTargetRead { f.session.beginEditing(other) }
        #expect(!f.session.submitCommand())
        #expect(f.session.commandDraft == source && f.session.activeEditDraft?.baseline == other)
        for item in [first, other] {
            #expect(try f.store.readTaskRelations(item.definition.reference.object, limit: 1).assignment.parent == nil)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func relationshipReadCannotReplaceALaterEditor(duringFinalRead: Bool, failsAfterSelection: Bool) throws {
        let f = try CoreTaskSessionFixture(withTaskParents: true); defer { f.close() }
        let child = try f.seed("Child"), parent = try f.seed("Parent"), later = try f.seed("Later")
        let tasks = f.session
        tasks.commandDraft = "/task parent Child --parent Parent"
        try #require(tasks.submitCommand())
        tasks.beginEditing(child)
        let assignment = try #require(tasks.taskParents.relations?.assignment)
        let ticket = tasks.taskParents.ticket(for: assignment, session: tasks)
        let readReply = {
            tasks.beginEditing(later)
            tasks.reportFeedback("Keep newer feedback")
            if failsAfterSelection { throw TaskPersistenceError.unavailable }
        }
        if duringFinalRead { f.port.afterNextTargetRead { f.port.afterNextTargetRead(readReply) } }
        else { f.port.afterNextTargetRead(readReply) }
        tasks.taskParents.open(parent.definition.reference.object, from: ticket, session: tasks)
        #expect(tasks.activeEditDraft?.baseline == later)
        #expect(tasks.messageKey == "Keep newer feedback")
        tasks.beginEditing(child)
        #expect(tasks.taskParents.relations?.assignment == assignment)
        tasks.taskParents.open(parent.definition.reference.object, from: ticket, session: tasks)
        #expect(tasks.activeEditDraft?.baseline == child)
    }

    @Test(arguments: [false, true])
    func historyRelationshipRefreshCannotReplaceTheNewEditor(failsAfterSelection: Bool) throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let old = try f.seed("Old"), current = try f.seed("Current")
        let relations = ParentReplyLossPort(f.store)
        let tasks = CoreTaskSession(port: f.port, library: f.library, taskParentPort: relations)
        tasks.beginEditing(old)
        relations.afterNextRelationsRead {
            tasks.beginEditing(current)
            tasks.reportFeedback("Keep newer feedback")
            if failsAfterSelection { throw TaskPersistenceError.unavailable }
        }

        #expect(tasks.taskParents.refreshAfterHistory(session: tasks) == .superseded)
        #expect(tasks.activeEditDraft?.baseline == current)
        #expect(tasks.taskParents.relations?.assignment.child == current.definition.reference.object)
        #expect(tasks.messageKey == "Keep newer feedback")
    }

    @Test func pagingFailureDoesNotPublishAnOldPageRefreshToTheNewEditor() throws {
        let f = try CoreTaskSessionFixture(withTaskParents: true); defer { f.close() }
        let parent = try f.seed("Parent"), later = try f.seed("Later")
        for index in 0...20 {
            _ = try f.seed("Child\(index)")
            f.session.commandDraft = "/task parent Child\(index) --parent Parent"
            try #require(f.session.submitCommand())
        }
        let relations = ParentReplyLossPort(f.store)
        let tasks = CoreTaskSession(port: f.port, library: f.library, taskParentPort: relations)
        tasks.beginEditing(parent)
        try #require(tasks.taskParents.relations?.next != nil)
        relations.afterNextRelationsRead {
            relations.afterNextRelationsRead {
                tasks.beginEditing(later)
                tasks.reportFeedback("Keep newer feedback")
            }
            throw TaskPersistenceError.unavailable
        }

        #expect(!tasks.invoke(.childrenMore))
        #expect(tasks.taskParents.relations?.assignment.child == later.definition.reference.object)
        #expect(tasks.messageKey == "Keep newer feedback")
    }

    @Test func parentAndChildResolveIndependentlyOfTheLoadedFirstTaskPage() throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        for index in 0..<102 {
            let mutation = try CoreTaskRequests.mutation(.create, fields: ["title": "Pagination \(index)", "body": "Sample"],
                item: nil, library: f.library)
            _ = try f.store.commit(.init(reference: f.request(), mutation: mutation))
        }
        let session = CoreTaskSession(port: f.store, library: f.library)
        try session.refresh()
        let page = try f.store.listTasks(limit: 110)
        let parent = page.items[100], child = page.items[101]
        #expect(session.items.count == 100 && !session.items.contains(parent) && !session.items.contains(child))
        session.commandDraft = "/task parent \"\(child.definition.title)\" --parent \"\(parent.definition.title)\""
        #expect(session.submitCommand())
        session.commandDraft = "/task open \"\(parent.definition.title)\""
        #expect(session.submitCommand())
        #expect(session.taskParents.relations?.children == [child.definition])
        let displayed = try #require(session.taskParents.relations?.assignment)
        let ticket = session.taskParents.ticket(for: displayed, session: session)
        session.taskParents.open(child.definition.reference.object, from: ticket, session: session)
        #expect(session.activeEditDraft?.baseline == child && session.taskParents.relations?.parent == parent.definition)
        let invalid = "/task parent \"\(child.definition.title)\" --parent \"\(parent.definition.title)\" --parent \"\(child.definition.title)\""
        session.commandDraft = invalid
        #expect(!session.submitCommand() && session.commandDraft == invalid)
        #expect(session.taskParents.relations?.parent == parent.definition)
    }

    private func open(_ host: OrdinaryLibraryWorkspaceSession, create: Bool) async throws -> CoreWorkspaceSession {
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(create ? "/library create" : "/library open", in: host))
        await host.work?.value
        return try #require(host.workspace)
    }
}

private final class ParentReplyLossPort: TaskParentPersistencePort, @unchecked Sendable {
    let store: TemporaryTaskStore
    private let lock = NSLock()
    private var recorded: [TaskParentRequest] = []
    private var nextRelationsRead: (() throws -> Void)?
    var requests: [TaskParentRequest] { lock.withLock { recorded } }
    init(_ store: TemporaryTaskStore) { self.store = store }
    func afterNextRelationsRead(_ action: @escaping () throws -> Void) {
        lock.withLock { nextRelationsRead = action }
    }
    func readTaskRelations(_ object: ObjectRef, limit: Int, after: TaskChildrenCursor?) throws -> TaskParentRelations {
        let page = try store.readTaskRelations(object, limit: limit, after: after)
        let callback = lock.withLock {
            let callback = nextRelationsRead
            nextRelationsRead = nil
            return callback
        }
        try callback?()
        return page
    }
    func commitTaskParent(_ request: TaskParentRequest) throws -> CommitOutcome<TaskParentAssignment> {
        let losesReply = lock.withLock { recorded.append(request); return recorded.count == 1 }
        let output = try store.commitTaskParent(request)
        return losesReply ? .indeterminate(request.reference) : output
    }
    func resolveTaskParent(_ reference: CommitRequestRef) throws -> CommitOutcome<TaskParentAssignment>? {
        try store.resolveTaskParent(reference)
    }
}
