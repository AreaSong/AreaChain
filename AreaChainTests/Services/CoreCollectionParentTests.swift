import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCollectionParentTests {
    @Test func commandsKeepActiveChildrenAndDirtyTitleWhenTheParentIsRecycledAndRestored() async throws {
        let f = try CollectionHierarchyFixture()
        defer { try? f.store.close() }
        let ancestor = try f.seed("Ancestor"), child = try f.seed("Child")
        try await f.accept("/collection open Child")
        let draft = try #require(f.collections.activeDraft)
        draft.title = "Uncommitted title"
        try await f.accept("/集合 设置父集合 Child --parent Ancestor")
        #expect(f.parents.relations?.parent == ancestor)
        #expect(f.collections.activeDraft === draft && draft.title == "Uncommitted title")
        let assignment = try #require(f.parents.relations?.assignment)
        let request = try f.store.listCollectionParentHistory(child.reference.object, limit: 1, after: nil)
        let original = try #require(request.entries.first?.request)

        try await f.accept("/collection delete Ancestor")
        #expect(f.parents.relations?.parent?.isDeleted == true && f.parents.relations?.assignment == assignment)
        try await f.accept("/collection list")
        #expect(f.collections.items.contains(child) && !f.collections.items.contains { $0.reference.object == ancestor.reference.object })
        let invalid = "/collection open-parent Child"
        f.command(invalid)
        await f.settle()
        #expect(f.workspace.tasks.commandDraft == invalid && f.collections.activeDraft === draft)
        try await f.accept("/collection restore Ancestor")
        #expect(f.parents.relations?.parent?.isDeleted == false && f.parents.relations?.assignment == assignment)
        try await f.accept("/collection open-parent Child")
        #expect(f.collections.editing == ancestor.reference.object)
        try await f.accept("/collection open-child Ancestor --child Child")
        #expect(f.collections.activeDraft === draft && draft.title == "Uncommitted title")
        try await f.accept("/collection discard --target @current")

        try f.store.close()
        let opened = try f.disk.slot.openExisting()
        defer { try? opened.store.close() }
        let fresh = try CollectionHierarchyFixture(disk: f.disk, store: opened.store, library: opened.library)
        try await fresh.accept("/collection parent-history Child")
        #expect(fresh.parents.history?.entries.first?.request == original)
        try await fresh.accept(fresh.recovery("parent-resolve", original))
        #expect(fresh.parents.relations?.assignment == assignment)
        let durableChild = try opened.store.readCollection(child.reference.object)
        #expect(durableChild == child)
    }

    @Test func unknownReceiptAndLaterSameInputKeepTheRealCurrentGraph() async throws {
        let f = try CollectionHierarchyFixture()
        defer { try? f.store.close() }
        let child = try f.seed("Child"), old = try f.seed("Old parent"), newer = try f.seed("New parent")
        try await f.accept("/collection open Child")
        let fault = CollectionHierarchyFault(f.store), hold = CollectionHierarchyLatch()
        fault.lose(hold)
        f.parents.replacePort(fault)
        let source = "/collection reparent Child --parent \"Old parent\""
        f.command(source)
        try await hold.waitUntilEntered()
        f.workspace.tasks.commandDraft = source
        hold.release()
        await f.settle()
        let original = try #require(f.parents.pendingReference)
        #expect(!f.workspace.checkCanClose() && f.workspace.tasks.commandDraft == source)
        let external = try f.store.readCollectionRelations(child.reference.object, limit: 1, after: nil)
        try f.attach(child, to: newer, expected: external.assignment.revision)
        try await f.accept(f.recovery("parent-retry", original))
        #expect(f.parents.pendingReference == nil && f.parents.relations?.parent == newer)
        let history = try f.store.listCollectionParentHistory(child.reference.object, limit: 4, after: nil)
        #expect(history.entries.count == 2 && history.entries.last?.request == original)
        #expect(history.entries.last?.assignment.parent == old.reference.object)
    }

    @Test func observedParentTombstoneRejectsStaleHierarchyProjection() async throws {
        let f = try CollectionHierarchyFixture()
        defer { try? f.store.close() }
        let child = try f.seed("Child"), parent = try f.seed("Ancestor")
        try f.attach(child, to: parent)
        let before = try f.store.readCollectionRelations(child.reference.object, limit: 20, after: nil)
        _ = try f.recycle(parent)
        try await f.accept("/collection open Child")
        #expect(f.parents.relations?.parent?.isDeleted == true)
        let fault = CollectionHierarchyFault(f.store)
        f.parents.replacePort(fault)
        fault.replaceRead(with: before)
        let source = "/collection hierarchy Child"
        f.command(source)
        await f.settle()
        #expect(f.workspace.tasks.commandDraft == source)
        #expect(f.parents.relations == nil && f.collections.editing == child.reference.object)
    }

    @Test func olderReadCannotOverwriteASecondOpenOfTheSameCollection() async throws {
        let f = try CollectionHierarchyFixture()
        defer { try? f.store.close() }
        let child = try f.seed("Child"), before = try f.seed("Before"), after = try f.seed("After")
        try f.attach(child, to: before)
        let fault = CollectionHierarchyFault(f.store), hold = CollectionHierarchyLatch()
        f.parents.replacePort(fault)
        try await f.accept("/collection open Child")
        fault.delay(hold)
        let held = Task { await f.parents.refreshSelection(f.collections) }
        try await hold.waitUntilEntered()
        try f.attach(child, to: after)
        try await f.accept("/collection open Child")
        hold.release()
        await held.value
        #expect(f.parents.relations?.parent == after && f.collections.editing == child.reference.object)
    }

    @Test func pendingChildPageCannotPublishDuringASecondOpenOfTheSameCollection() async throws {
        let f = try CollectionHierarchyFixture()
        defer { try? f.store.close() }
        let owner = try f.seed("Owner")
        for index in 0..<21 { try f.attach(f.seed("Child \(index)"), to: owner) }
        let fault = CollectionHierarchyFault(f.store)
        try f.collections.replacePort(fault)
        try await f.accept("/collection open Owner")
        let original = try #require(f.parents.relations)
        try #require(original.children.count == 20 && original.next != nil)
        let page = CollectionHierarchyLatch(), target = CollectionHierarchyLatch()
        defer { page.release(); target.release() }
        fault.delay(page)
        let command = "/collection children-more Owner"
        f.command(command)
        try await page.waitUntilEntered()
        fault.delayTarget(target)
        try f.collections.open(.reference(owner.reference.object))
        try await target.waitUntilEntered()

        page.release()
        await f.parents.work?.value
        #expect(f.parents.relations == original && f.workspace.tasks.commandDraft == command)
        target.release()
        await f.collections.work?.value
        #expect(f.parents.relations == original && f.workspace.tasks.commandDraft == command)
    }

    @Test func coldRecoveryKeepsInputWhenTheCurrentRelationshipCannotBeRead() async throws {
        let f = try CollectionHierarchyFixture()
        defer { try? f.store.close() }
        let child = try f.seed("Child"), owner = try f.seed("Owner")
        try f.attach(child, to: owner)
        let history = try f.store.listCollectionParentHistory(child.reference.object, limit: 1, after: nil)
        let original = try #require(history.entries.first?.request)
        let fault = CollectionHierarchyFault(f.store)
        let unrelated = try f.store.readCollectionRelations(owner.reference.object, limit: 1, after: nil)
        fault.replaceRead(with: unrelated)
        f.parents.replacePort(fault)
        let source = f.recovery("parent-resolve", original)

        f.command(source)
        await f.settle()
        #expect(f.collections.editing == nil && f.parents.relations == nil)
        #expect(f.workspace.tasks.commandDraft == source)
        #expect(f.parents.messageKey == "collections.parent.readFailed")
        f.parents.replacePort(f.store)
        try await f.accept(source)
        #expect(f.parents.messageKey == "collections.parent.verified" && f.collections.editing == nil)
    }

    @Test func slowHistoryDoesNotNavigateBackToAnEarlierSelection() async throws {
        let f = try CollectionHierarchyFixture()
        defer { try? f.store.close() }
        let child = try f.seed("Child"), owner = try f.seed("Owner")
        try f.attach(child, to: owner)
        let fault = CollectionHierarchyFault(f.store), history = CollectionHierarchyLatch()
        defer { history.release() }
        f.parents.replacePort(fault)
        try await f.accept("/collection open Child")
        fault.delayHistory(history)
        let source = "/collection parent-history Child"
        f.command(source)
        try await history.waitUntilEntered()
        try f.collections.open(.reference(owner.reference.object))
        await f.collections.work?.value
        history.release()
        await f.parents.work?.value
        #expect(f.collections.editing == owner.reference.object && f.parents.history == nil)
        #expect(f.workspace.tasks.commandDraft == source)
    }
}

@MainActor final class CollectionHierarchyFixture {
    let disk: OrdinaryLibraryWorkspaceFixture
    let store: TemporaryTaskStore
    let workspace: CoreWorkspaceSession
    let collections: CoreCollectionsSession
    let parents: CoreCollectionParents

    convenience init() throws {
        let disk = try OrdinaryLibraryWorkspaceFixture()
        let opened = try disk.slot.createAndOpen()
        try self.init(disk: disk, store: opened.store, library: opened.library)
    }

    init(disk: OrdinaryLibraryWorkspaceFixture, store: TemporaryTaskStore, library: LibraryID) throws {
        self.disk = disk
        self.store = store
        let assembly = try CoreWorkspaceAssembly(port: store, library: library, navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
        workspace = assembly.makeWorkspace()
        collections = .init(port: store, library: library, commandBuffer: workspace.tasks.commandBuffer)
        workspace.installCollections(collections)
        parents = try #require(collections.parents)
    }

    func command(_ source: String) {
        workspace.tasks.commandDraft = source
        _ = workspace.tasks.submitCommand()
    }

    func settle() async {
        await parents.work?.value
        await collections.work?.value
    }

    func accept(_ source: String) async throws {
        command(source)
        await settle()
        try #require(workspace.tasks.commandDraft.isEmpty, Comment(rawValue: source))
    }

    func recovery(_ command: String, _ reference: CommitRequestRef) -> String {
        "/collection \(command) --request \(reference.request.rawValue) --invocation \(reference.invocation.rawValue)"
    }

    func seed(_ title: String) throws -> ManualCollectionSnapshot {
        let time = try Instant(Date(timeIntervalSinceReferenceDate: 100))
        let value = try ManualCollectionSnapshot(reference: .init(object: .init(library: workspace.library, object: .fresh()), revision: .fresh()),
            title: title, createdAt: time, modifiedAt: time, members: [])
        guard case .committed(let receipt) = try store.commitCollection(.init(reference: request(), mutation: .create(value))) else {
            throw CoreCollectionFailure.invalidInput
        }
        return receipt.output
    }

    func attach(_ child: ManualCollectionSnapshot, to parent: ManualCollectionSnapshot, expected: ObjectRevision? = nil) throws {
        let graph = try expected ?? store.readCollectionRelations(child.reference.object, limit: 1, after: nil).assignment.revision
        let input = CollectionParentRequest(reference: request(), child: child.reference, parent: parent.reference,
            context: .init(expectedRevision: graph, newRevision: .fresh()))
        guard case .committed = try store.commitCollectionParent(input) else { throw CoreCollectionFailure.invalidInput }
    }

    func recycle(_ value: ManualCollectionSnapshot) throws -> ManualCollectionSnapshot {
        let time = try Instant(Date(timeIntervalSinceReferenceDate: 200))
        let edit = CollectionDeletion(object: value.reference.object, expectedRevision: value.reference.revision, newRevision: .fresh(), modifiedAt: time,
            effectiveAt: time)
        guard case .committed(let receipt) = try store.commitCollection(.init(reference: request(), mutation: .delete(edit))) else {
            throw CoreCollectionFailure.invalidInput
        }
        return receipt.output
    }

    private func request() -> CommitRequestRef { .init(library: workspace.library, invocation: .fresh(), request: .fresh()) }
}

private final class CollectionHierarchyFault: CollectionParentPersistencePort, CollectionPersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var pauseRead: CollectionHierarchyLatch?
    private var pauseWrite: CollectionHierarchyLatch?
    private var pauseTarget: CollectionHierarchyLatch?
    private var pauseHistory: CollectionHierarchyLatch?
    private var override: CollectionParentRelations?

    init(_ store: TemporaryTaskStore) { self.store = store }
    func lose(_ latch: CollectionHierarchyLatch) { lock.withLock { pauseWrite = latch } }
    func delay(_ latch: CollectionHierarchyLatch) { lock.withLock { pauseRead = latch } }
    func delayTarget(_ latch: CollectionHierarchyLatch) { lock.withLock { pauseTarget = latch } }
    func delayHistory(_ latch: CollectionHierarchyLatch) { lock.withLock { pauseHistory = latch } }
    func replaceRead(with page: CollectionParentRelations) { lock.withLock { override = page } }

    func readCollectionRelations(_ object: ObjectRef, limit: Int, after: CollectionChildCursor?) throws -> CollectionParentRelations {
        let (latch, replacement) = lock.withLock { let old = pauseRead; pauseRead = nil; return (old, override) }
        let value = try replacement ?? store.readCollectionRelations(object, limit: limit, after: after)
        try latch?.pause()
        return value
    }

    func commitCollectionParent(_ request: CollectionParentRequest) throws -> CommitOutcome<CollectionParentAssignment> {
        let result = try store.commitCollectionParent(request)
        let latch = lock.withLock { let old = pauseWrite; pauseWrite = nil; return old }
        if let latch, case .committed = result { try latch.pause(); return .indeterminate(request.reference) }
        return result
    }

    func resolveCollectionParent(_ reference: CommitRequestRef) throws -> CommitOutcome<CollectionParentAssignment>? {
        try store.resolveCollectionParent(reference)
    }

    func listCollectionParentHistory(_ object: ObjectRef, limit: Int, after: CollectionParentHistoryCursor?) throws -> CollectionParentHistoryPage {
        let latch = lock.withLock { let old = pauseHistory; pauseHistory = nil; return old }
        let page = try store.listCollectionParentHistory(object, limit: limit, after: after)
        try latch?.pause()
        return page
    }

    func readCollectionTarget(_ target: CollectionTargetLookup) throws -> ManualCollectionSnapshot {
        let latch = lock.withLock { let old = pauseTarget; pauseTarget = nil; return old }
        let value = try store.readCollectionTarget(target)
        try latch?.pause()
        return value
    }

    func readCollection(_ object: ObjectRef) throws -> ManualCollectionSnapshot? { try store.readCollection(object) }
    func listCollections(limit: Int, after: ObjectID?) throws -> CollectionPage { try store.listCollections(limit: limit, after: after) }
    func commitCollection(_ request: LocalCollectionRequest) throws -> CommitOutcome<ManualCollectionSnapshot> { try store.commitCollection(request) }
    func resolveCollection(_ reference: CommitRequestRef) throws -> CommitOutcome<ManualCollectionSnapshot>? { try store.resolveCollection(reference) }
    func readCollectionResult(_ reference: CommitRequestRef) throws -> CollectionStoredResult? { try store.readCollectionResult(reference) }
}

private final class CollectionHierarchyLatch: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var entered = false

    func pause() throws {
        lock.withLock { entered = true }
        guard semaphore.wait(timeout: .now() + 8) == .success else { throw CoreCollectionFailure.invalidInput }
    }

    func release() { semaphore.signal() }

    func waitUntilEntered() async throws {
        for _ in 0..<300 {
            if lock.withLock({ entered }) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CoreCollectionFailure.invalidInput
    }
}
