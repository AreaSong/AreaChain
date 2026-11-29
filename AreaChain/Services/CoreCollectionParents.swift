import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

struct CoreCollectionParentObservation {
    let child: ObjectRevisionRef
    let graph: ObjectRevision
    let draft: UUID
}

@MainActor @Observable final class CoreCollectionParents {
    private struct CheckedPage {
        let page: CollectionParentRelations
        let snapshots: [ManualCollectionSnapshot]
        let proof: [CollectionRestorationCheck]
    }

    private struct Intent {
        let request: CollectionParentRequest
        let output: CollectionParentAssignment
        let changed: Bool
        let submission: CoreCommandSubmission?
    }

    private var port: any CollectionParentPersistencePort
    private let library: LibraryID
    private let buffer: CoreCommandBuffer
    private let pageSize = 20
    private var pending: Intent?
    private(set) var work: Task<Void, Never>?
    private(set) var relations: CollectionParentRelations?
    private var readGeneration = UUID()
    private(set) var historyOwner: ObjectRef?
    private(set) var historyTitle: String?
    private(set) var history: CollectionParentHistoryPage?
    private(set) var messageKey = "collections.parent.ready" { didSet { onFeedback?(messageKey) } }
    var onFeedback: ((String) -> Void)?
    var parentName = ""

    var pendingReference: CommitRequestRef? { pending?.request.reference }
    var canClose: Bool { work == nil && pending == nil }

    init(port: any CollectionParentPersistencePort, library: LibraryID, buffer: CoreCommandBuffer) {
        self.port = port
        self.library = library
        self.buffer = buffer
    }

    func invalidateSelectionRead() { readGeneration = UUID() }

    func clearSelection() {
        invalidateSelectionRead()
        relations = nil
    }

    func replacePort(_ port: any CollectionParentPersistencePort) {
        self.port = port
        clearSelection()
        history = nil
        historyOwner = nil
        historyTitle = nil
    }

    @discardableResult func refreshSelection(_ session: CoreCollectionsSession) async -> Bool {
        guard let object = session.editing else { clearSelection(); return true }
        let generation = UUID()
        readGeneration = generation
        do {
            let checked = try await read(object, limit: pageSize, session: session)
            guard session.editing == object, readGeneration == generation else { return false }
            try session.rememberHierarchySnapshots(checked.snapshots, proof: checked.proof)
            relations = checked.page
            return true
        } catch {
            if session.editing == object, readGeneration == generation { relations = nil; messageKey = "collections.parent.readFailed" }
            return false
        }
    }

    func change(_ owner: CollectionTargetLookup, to target: CollectionTargetLookup?, seen: CoreCollectionParentObservation?,
                command: CoreCommandSubmission?, session: CoreCollectionsSession) throws {
        guard pending == nil else { throw CoreCollectionFailure.unresolved }
        let generation = readGeneration
        try start {
            try self.requireInput(command)
            let child = try await session.readCurrent(owner)
            let original = try await self.read(child.reference.object, limit: 1, session: session).page
            guard original.owner == child else { throw TaskPersistenceError.staleRevision }
            if let seen {
                guard self.readGeneration == generation, seen.child == child.reference, seen.graph == original.assignment.revision,
                      session.editing == child.reference.object, session.activeDraft?.id == seen.draft else {
                    throw TaskPersistenceError.staleRevision
                }
            }
            let parent: ManualCollectionSnapshot?
            if let target { parent = try await session.readCurrent(target) }
            else { parent = nil }
            try self.requireInput(command)
            if let seen, self.readGeneration != generation || session.editing != seen.child.object || session.activeDraft?.id != seen.draft {
                throw TaskPersistenceError.staleRevision
            }

            let current = original.assignment, nextRevision = ObjectRevision.fresh()
            let reference = CommitRequestRef(library: self.library, invocation: .fresh(), request: .fresh())
            let next = parent?.reference.object
            let changed = current.parent != next
            let request = CollectionParentRequest(reference: reference, child: child.reference, parent: parent?.reference,
                context: .init(expectedRevision: current.revision, newRevision: nextRevision))
            let output = CollectionParentAssignment(child: current.child, parent: next, revision: changed ? nextRevision : current.revision)
            let intent = Intent(request: request, output: output, changed: changed, submission: command)
            self.pending = intent
            try await self.commit(intent, session: session)
        }
    }

    func recover(_ reference: CommitRequestRef, retry: Bool, command: CoreCommandSubmission?, session: CoreCollectionsSession) throws {
        guard reference.library == library, pendingReference.map({ $0 == reference }) ?? true else { throw CoreCollectionFailure.invalidInput }
        let intent = pending, port = port
        try start {
            try self.requireInput(command)
            let receipt = try await CoreCollectionsSession.io { try port.resolveCollectionParent(reference) }
            if let receipt {
                if try await self.accept(receipt, reference: reference, intent: intent, session: session) {
                    if let command { self.buffer.acknowledge(command) }
                }
            } else if retry, let intent {
                try self.requireInput(command)
                try await self.commit(intent, recovery: command, session: session)
            } else { self.messageKey = "collections.parent.notRecorded" }
        }
    }

    func moreChildren(_ owner: CollectionTargetLookup, cursor expected: CollectionChildCursor?, seen: CoreCollectionParentObservation?,
                      command: CoreCommandSubmission?, session: CoreCollectionsSession) throws {
        let generation = readGeneration
        try start {
            let source = try await session.readCurrent(owner).reference.object
            guard self.readGeneration == generation, let original = self.relations, original.assignment.child == source, let cursor = original.next,
                  session.editing == source, expected.map({ $0 == cursor }) ?? true else { throw CoreCollectionFailure.invalidInput }
            if let seen {
                guard seen.child == original.owner.reference, seen.graph == original.assignment.revision,
                      session.activeDraft?.id == seen.draft else { throw CoreCollectionFailure.invalidInput }
            }
            do {
                let checked = try await self.read(source, limit: self.pageSize, after: cursor, session: session)
                let next = checked.page
                try self.requireInput(command)
                guard self.readGeneration == generation, self.relations == original, session.editing == source, next.assignment == original.assignment,
                      next.owner == original.owner, next.parent == original.parent else { throw CoreCollectionFailure.invalidInput }
                try session.rememberHierarchySnapshots(checked.snapshots, proof: checked.proof)
                self.relations = .init(owner: next.owner, assignment: next.assignment, parent: next.parent,
                    children: original.children + next.children, next: next.next)
                if let command { self.buffer.acknowledge(command) }
                self.messageKey = "collections.parent.ready"
            } catch TaskPersistenceError.staleRevision {
                guard self.readGeneration == generation, self.relations == original, session.editing == source else { return }
                try self.requireInput(command)
                if await self.refreshSelection(session) { self.messageKey = "collections.parent.pageChanged" }
            }
        }
    }

    func showHistory(_ owner: CollectionTargetLookup, more: Bool, cursor expected: CollectionParentHistoryCursor?,
                     command: CoreCommandSubmission?, session: CoreCollectionsSession) throws {
        let port = port, generation = readGeneration
        try start {
            let source = try await session.readHierarchyHistoryTarget(owner)
            let object = source.reference.object
            let previous = self.history
            let after = more && self.historyOwner == object ? previous?.next : nil
            if more && (after == nil || expected.map({ $0 != after }) == true) { throw CoreCollectionFailure.invalidInput }
            let pageSize = self.pageSize
            let result = try await CoreCollectionsSession.io { try port.listCollectionParentHistory(object, limit: pageSize, after: after) }
            try self.requireInput(command)
            guard self.readGeneration == generation else { throw CoreCollectionFailure.invalidInput }
            let displayed = more ? previous?.entries ?? [] : []
            let entries = displayed + result.entries
            guard result.entries.count <= self.pageSize, result.next == nil || (result.entries.count == self.pageSize && result.next?.owner == object),
                  Set(entries.map(\.request)).count == entries.count, entries.allSatisfy({ $0.request.library == self.library &&
                      $0.assignment.child == object && $0.assignment.parent.map { $0.library == self.library && $0 != object } != false }) else {
                throw CoreCollectionFailure.invalidInput
            }
            self.historyOwner = object
            self.historyTitle = source.title
            self.history = .init(entries: entries, next: result.next)
            if !source.isDeleted, session.editing != object {
                try session.open(.reference(object), command: command, expected: source.reference)
            } else if let command { self.buffer.acknowledge(command) }
            self.messageKey = "collections.parent.ready"
        }
    }

    func openRelative(_ owner: CollectionTargetLookup, child: CollectionTargetLookup?, seen: CoreCollectionParentObservation?,
                      destination: ObjectRevisionRef?, command: CoreCommandSubmission?, session: CoreCollectionsSession) throws {
        let generation = readGeneration
        try start {
            let origin = try await session.readCurrent(owner)
            let original = try await self.read(origin.reference.object, limit: 1, session: session).page
            guard original.owner == origin else { throw TaskPersistenceError.staleRevision }
            if let seen {
                guard self.readGeneration == generation, original.owner.reference == seen.child, original.assignment.revision == seen.graph,
                      session.editing == seen.child.object, session.activeDraft?.id == seen.draft else { throw TaskPersistenceError.staleRevision }
            }
            let target: ManualCollectionSnapshot
            if let child {
                let value = try await session.readCurrent(child)
                let childPage = try await self.read(value.reference.object, limit: 1, session: session).page
                guard childPage.owner == value, childPage.assignment.parent == origin.reference.object,
                      childPage.assignment.revision == original.assignment.revision else { throw CoreCollectionFailure.invalidInput }
                target = value
            } else {
                guard let parent = original.parent, !parent.isDeleted else { throw CoreCollectionFailure.invalidInput }
                target = parent
            }
            try self.requireInput(command)
            guard destination.map({ $0 == target.reference }) ?? true,
                  seen.map({ self.readGeneration == generation && session.editing == $0.child.object && session.activeDraft?.id == $0.draft }) ?? true else {
                throw TaskPersistenceError.staleRevision
            }
            try session.open(.reference(target.reference.object), command: command, expected: target.reference)
        }
    }

    private func commit(_ intent: Intent, recovery: CoreCommandSubmission? = nil, session: CoreCollectionsSession) async throws {
        let port = port
        let receipt = try await CoreCollectionsSession.io { try port.commitCollectionParent(intent.request) }
        if try await accept(receipt, reference: intent.request.reference, intent: intent, session: session) {
            if let recovery { buffer.acknowledge(recovery) }
        }
    }

    private func accept(_ receipt: CommitOutcome<CollectionParentAssignment>, reference: CommitRequestRef,
                        intent: Intent?, session: CoreCollectionsSession) async throws -> Bool {
        let value: CollectionParentAssignment, changed: Bool
        switch receipt {
        case .committed(let result), .alreadyCommitted(let result):
            guard result.request == reference else { throw CoreCollectionFailure.unresolved }
            value = result.output
            changed = true
        case .noChange(let result):
            guard result.request == reference else { throw CoreCollectionFailure.unresolved }
            value = result.output
            changed = false
        case .indeterminate:
            throw CoreCollectionFailure.unresolved
        case .rejected(let reason):
            if intent != nil { pending = nil }
            messageKey = reason == .invalidInput ? "collections.parent.invalid" : "collections.parent.conflict"
            return false
        }
        guard value.child.library == library, value.parent.map({ $0.library == library && $0 != value.child }) ?? true,
              intent.map({ $0.output == value && $0.changed == changed }) ?? true else { throw CoreCollectionFailure.unresolved }
        if intent != nil { pending = nil }
        if let submitted = intent?.submission { buffer.acknowledge(submitted) }
        do {
            try await readCurrentAfterReceipt(value.child, session: session)
            messageKey = intent == nil ? "collections.parent.verified" : "collections.parent.saved"
            return true
        } catch {
            messageKey = intent == nil ? "collections.parent.readFailed" : "collections.parent.savedRefreshFailed"
            return false
        }
    }

    private func readCurrentAfterReceipt(_ child: ObjectRef, session: CoreCollectionsSession) async throws {
        let current = try await session.readHierarchyHistoryTarget(.reference(child))
        if session.editing == child, !current.isDeleted {
            guard await refreshSelection(session) else { throw CoreCollectionFailure.invalidInput }
            return
        }
        if !current.isDeleted {
            let checked = try await read(child, limit: 1, session: session)
            guard checked.page.owner == current else { throw TaskPersistenceError.staleRevision }
            try session.rememberHierarchySnapshots(checked.snapshots, proof: checked.proof)
        }
        await refreshSelection(session)
    }

    private func read(_ object: ObjectRef, limit: Int, after: CollectionChildCursor? = nil,
                      session: CoreCollectionsSession) async throws -> CheckedPage {
        let port = port
        let page = try await CoreCollectionsSession.io { try port.readCollectionRelations(object, limit: limit, after: after) }
        let children = page.children.map(\.reference.object), keys = children.map { $0.object.rawValue.uuidString }
        guard page.owner.reference.object == object, !page.owner.isDeleted, page.assignment.child == object,
              page.assignment.parent == page.parent?.reference.object, page.assignment.parent != object,
              children.count <= limit, Set(children).count == children.count, !children.contains(object),
              page.assignment.parent.map({ !children.contains($0) }) ?? true, page.children.allSatisfy({ !$0.isDeleted }),
              keys == keys.sorted(), after.map({ cursor in cursor.revision == page.assignment.revision &&
                  keys.allSatisfy { $0 > cursor.after.rawValue.uuidString } }) ?? true else { throw CoreCollectionFailure.invalidInput }
        if let next = page.next {
            guard next.owner == object, next.revision == page.assignment.revision, next.after == children.last?.object, children.count == limit else {
                throw CoreCollectionFailure.invalidInput
            }
        }
        let snapshots = [page.owner] + (page.parent.map { [$0] } ?? []) + page.children
        let proof = try await session.qualifyHierarchySnapshots(snapshots)
        return .init(page: page, snapshots: snapshots, proof: proof)
    }

    private func requireInput(_ command: CoreCommandSubmission?) throws {
        try Task.checkCancellation()
        if let command, !buffer.matches(command) { throw CoreCollectionFailure.invalidInput }
    }

    private func start(_ run: @escaping @MainActor () async throws -> Void) throws {
        guard work == nil else { throw CoreCollectionFailure.busy }
        messageKey = "collections.parent.processing"
        work = Task {
            defer { self.work = nil }
            do { try await run() }
            catch TaskPersistenceError.staleRevision { self.messageKey = "collections.parent.conflict" }
            catch { self.messageKey = self.pending == nil ? "collections.parent.readFailed" : "collections.parent.uncertain" }
        }
    }
}
