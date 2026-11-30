import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation
import Observation

enum CoreResourceFailure: Error { case invalidInput, unresolvedRequest, rejected, dirtyDraft }

private enum CoreResourceOrigin {
    case creator(id: UUID, generation: UUID)
    case editor(object: ObjectRef, id: UUID, generation: UUID, sourceID: UUID?)
    case lifecycle(ResourceSnapshot, ResourceStatusEdit)
}

private struct CoreResourcePending {
    let prepared: CoreResourcePrepared
    let origin: CoreResourceOrigin
    let command: CoreCommandSubmission?
    var request: LocalResourceRequest?
    var started = false
}

/// 仅连接普通合成资料库端口；来源和暂存不是发布，明确回执才确认提交。
@MainActor @Observable
final class CoreResourceSession {
    private var port: any ResourcePersistencePort { didSet { resourcePortGeneration = UUID() } }
    private(set) var resourcePortGeneration = UUID()
    let library: LibraryID
    let commandBuffer: CoreCommandBuffer
    private let clock: () -> Date
    private var pending: [ObjectRef: CoreResourcePending] = [:]
    private var processing: Set<ObjectRef> = []
    private(set) var creator = CoreResourceCreateDraft()
    private(set) var drafts: [ObjectRef: CoreResourceEditDraft] = [:]
    private(set) var editing: ObjectRef?
    private(set) var items: [ResourceSnapshot] = []
    private(set) var next: ObjectID?
    private(set) var listGeneration = UUID()
    private(set) var showsRecycled = false
    private(set) var recycledItems: [ResourceSnapshot] = []
    private(set) var recycledNext: ObjectID?
    private(set) var heldDrafts: Set<ObjectRef> = []
    private(set) var creatorIsHeld = false
    @ObservationIgnored var onLifecycleRead: ((ObjectRef, Bool) -> Void)?
    @ObservationIgnored var onConfirmedContentChange: (() -> Void)?
    private(set) var messageKey = "core.tasks.ready"

    init(port: any ResourcePersistencePort, library: LibraryID, commandBuffer: CoreCommandBuffer,
         clock: @escaping () -> Date = { .now }) {
        self.port = port; self.library = library; self.commandBuffer = commandBuffer; self.clock = clock
    }

    var supportsRecycling: Bool { port is any ResourceRecyclingPort }
    var activeDraft: CoreResourceEditDraft? { editing.flatMap { drafts[$0] } }
    var hasPendingRequests: Bool { !pending.isEmpty }
    var pendingReferences: [ObjectRef] {
        pending.keys.sorted { $0.object.rawValue.uuidString < $1.object.rawValue.uuidString }
    }
    func pendingMetadata(_ object: ObjectRef) -> ResourceMetadata? { pending[object]?.prepared.metadata }
    func pendingRequest(_ object: ObjectRef) -> CommitRequestRef? { pending[object]?.prepared.reference }
    func canAbandonPending(_ object: ObjectRef) -> Bool {
        pending[object] != nil && pending[object]?.request == nil && !processing.contains(object)
    }
    @discardableResult func abandonPending(_ object: ObjectRef) -> Bool {
        run {
            guard self.canAbandonPending(object) else { throw CoreResourceFailure.unresolvedRequest }
            self.pending.removeValue(forKey: object)
            self.messageKey = "core.tasks.ready"
        }
    }
    func replacePort(_ value: any ResourcePersistencePort) { port = value; listGeneration = UUID() }
    func isDirty(_ object: ObjectRef) -> Bool { heldDrafts.contains(object) || drafts[object]?.isDirty == true || pending[object] != nil }
    func cleanDraftStamp(_ object: ObjectRef) -> CoreResourceCleanDraftStamp? {
        guard !heldDrafts.contains(object), let draft = drafts[object], !draft.isDirty, pending[object] == nil else { return nil }
        return .init(object: object, id: draft.id, generation: draft.generation)
    }
    func synchronizeCleanDraft(_ stamp: CoreResourceCleanDraftStamp) -> Bool {
        guard !heldDrafts.contains(stamp.object), let draft = drafts[stamp.object], draft.id == stamp.id, draft.generation == stamp.generation,
              !draft.isDirty, pending[stamp.object] == nil else { return true }
        do {
            let current = try readTarget(.reference(stamp.object))
            draft.acknowledge(current, generation: stamp.generation, sourceID: nil)
            return true
        } catch { return false }
    }
    func showCreator() { editing = nil }

    func readTarget(_ lookup: ResourceTargetLookup) throws -> ResourceSnapshot {
        if case .reference(let object) = lookup { try LibraryScope(library: library).validate(object) }
        let value = try port.readResourceTarget(lookup)
        try qualify(value)
        switch lookup {
        case .reference(let object): guard value.metadata.reference.object == object else { throw CoreResourceFailure.invalidInput }
        case .name(let name): guard value.metadata.name == name else { throw CoreResourceFailure.invalidInput }
        }
        return value
    }

    func openContent(_ reference: ContentReference) async throws -> ResourceRead {
        try LibraryScope(library: library).validate(reference.object)
        let port = self.port
        let read = try await Self.io { try port.openResource(reference) }
        try qualify(read.snapshot)
        guard read.snapshot.metadata.reference.object == reference.object,
              read.content.reference.object == reference.object else { throw CoreResourceFailure.invalidInput }
        switch reference {
        case .current: guard read.content == read.snapshot.content else { throw CoreResourceFailure.invalidInput }
        case .fixed(let version): guard read.content.reference == version else { throw CoreResourceFailure.invalidInput }
        }
        guard read.bytes != nil || read.content.byteCount > ResourceStageInput.maximumInlineByteCount else {
            throw ResourceValidation.missingBytes
        }
        return read
    }

    func openImageVersion(_ reference: ContentVersionRef) async throws -> ResourceVersionRead {
        try LibraryScope(library: library).validate(reference.object)
        let port = self.port
        let value = try await Self.io { try port.openResourceVersion(reference) }
        guard value.content.reference == reference else { throw CoreResourceFailure.invalidInput }
        return value
    }

    func readTableCSV(_ reference: ContentVersionRef) async throws -> [[String]] {
        try LibraryScope(library: library).validate(reference.object)
        let port = self.port
        return try await Self.io {
            try Task.checkCancellation()
            let input = try port.openResourceVersion(reference, maximumByteCount: DocumentTableCSV.maximumBytes)
            guard input.content.reference == reference, input.source.byteCount == input.content.byteCount else {
                throw ResourceValidation.corruptBytes
            }
            let count = input.content.byteCount
            guard count <= DocumentTableCSV.maximumBytes else { throw ResourceValidation.byteBudget }
            let bytes = try input.source.read(offset: 0, maximumByteCount: max(count, 1))
            guard bytes.count == count, SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == input.content.digest else {
                throw ResourceValidation.corruptBytes
            }
            try Task.checkCancellation()
            return try DocumentTableCSV.decode(bytes)
        }
    }

    func imageGalleryPage(after cursor: ObjectID, generation: UUID) async throws -> ResourcePage {
        guard listGeneration == generation else { throw CoreResourceFailure.invalidInput }
        let port = self.port
        let page = try await Self.io { try port.listResources(limit: 100, after: cursor) }
        guard listGeneration == generation else { throw CoreResourceFailure.invalidInput }
        try page.items.forEach { try qualify($0) }
        return page
    }

    @discardableResult func open(_ object: ObjectRef, expected: ObjectRevisionRef? = nil) -> Bool {
        run {
            let value = try self.readTarget(.reference(object))
            guard !self.heldDrafts.contains(object) else { throw CoreResourceFailure.dirtyDraft }
            self.showsRecycled = false
            guard expected.map({ $0 == value.metadata.reference }) ?? true else { throw CoreResourceFailure.invalidInput }
            if let pending = self.pending[object], case .creator = pending.origin {
                self.editing = nil; self.messageKey = "core.tasks.uncertain"; return
            }
            if let draft = self.drafts[object] {
                if !draft.isDirty, self.pending[object] == nil { self.drafts[object] = CoreResourceEditDraft(value) }
            } else { self.drafts[object] = CoreResourceEditDraft(value) }
            self.editing = object
        }
    }

    @discardableResult func saveCreator(protection: ResourceProtection = .ordinary,
                                       command: CoreCommandSubmission? = nil) async -> Bool {
        do { return await finishSave(try beginSaveCreator(protection: protection, command: command)) }
        catch { return run { throw error } }
    }

    @discardableResult func save(_ draft: CoreResourceEditDraft, command: CoreCommandSubmission? = nil) async -> Bool {
        do { return await finishSave(try beginSave(draft, command: command)) }
        catch { return run { throw error } }
    }

    /// 动作必须在排入异步任务前调用，冻结用户这一次提交并立即占用会话。
    func beginSaveCreator(protection: ResourceProtection = .ordinary,
                          command: CoreCommandSubmission? = nil) throws -> CoreResourceSaveOperation {
        let draft = creator
        guard !creatorIsHeld else { throw CoreResourceFailure.dirtyDraft }
        guard !pending.values.contains(where: {
            if case .creator(let id, _) = $0.origin { return id == draft.id }; return false
        }) else { throw CoreResourceFailure.unresolvedRequest }
        let prepared = try CoreResourceRequests.create(draft, library: library, at: clock(), protection: protection)
        return try register(prepared, origin: .creator(id: draft.id, generation: draft.generation), command: command)
    }

    func beginSave(_ draft: CoreResourceEditDraft, command: CoreCommandSubmission? = nil) throws -> CoreResourceSaveOperation {
        let object = draft.baseline.metadata.reference.object
        guard drafts[object] === draft, !heldDrafts.contains(object) else { throw CoreResourceFailure.invalidInput }
        guard pending[object] == nil else { throw CoreResourceFailure.unresolvedRequest }
        return try register(CoreResourceRequests.edit(draft, at: clock()),
            origin: .editor(object: object, id: draft.id, generation: draft.generation, sourceID: draft.source?.id), command: command)
    }

    func readRecycled(_ lookup: ResourceTargetLookup) throws -> ResourceSnapshot {
        guard let recycler = port as? any ResourceRecyclingPort else { throw CoreResourceFailure.invalidInput }
        let value = try recycler.readRecycledResourceTarget(lookup)
        try qualify(value, recycled: true)
        if case .reference(let object) = lookup, value.metadata.reference.object != object { throw CoreResourceFailure.invalidInput }
        if case .name(let name) = lookup, value.metadata.name != name { throw CoreResourceFailure.invalidInput }
        return value
    }

    @discardableResult func listRecycled(more: Bool = false) -> Bool {
        run {
            guard let recycler = self.port as? any ResourceRecyclingPort else { throw CoreResourceFailure.invalidInput }
            let cursor = more ? self.recycledNext : nil
            if more, cursor == nil { return }
            let page = try recycler.listRecycledResources(limit: 100, after: cursor)
            try page.items.forEach { try self.qualify($0, recycled: true) }
            self.recycledItems = more ? self.recycledItems + page.items : page.items
            self.recycledNext = page.next; self.showsRecycled = true
        }
    }

    func showActiveList() { showsRecycled = false }

    func beginLifecycle(_ expected: ResourceSnapshot, recycled: Bool, command: CoreCommandSubmission?) throws -> CoreResourceSaveOperation {
        guard supportsRecycling else { throw CoreResourceFailure.invalidInput }
        let object = expected.metadata.reference.object
        guard pending[object] == nil else { throw CoreResourceFailure.unresolvedRequest }
        if recycled, isDirty(object) { throw CoreResourceFailure.dirtyDraft }
        let current = try recycled ? readTarget(.reference(object)) : readRecycled(.reference(object))
        guard current == expected, current.metadata.isRecycled != recycled else { throw CoreResourceFailure.invalidInput }
        if !recycled { holdDraft(object) }
        let effectiveAt = try Instant(clock())
        let edit = ResourceStatusEdit(expected: current.metadata.reference, newRevision: .fresh(),
            modifiedAt: max(effectiveAt, current.metadata.modifiedAt), recycled: recycled, effectiveAt: effectiveAt)
        let prepared = CoreResourcePrepared(reference: .init(library: library, invocation: .fresh(), request: .fresh()),
            metadata: current.metadata, expectedRevision: current.metadata.reference.revision, version: current.content.reference,
            source: nil, existingContent: current.content)
        let operation = try register(prepared, origin: .lifecycle(current, edit), command: command)
        pending[object]?.request = .init(reference: prepared.reference, mutation: .setRecycled(edit))
        return operation
    }

    func inspect(_ expected: ObjectRevisionRef, version: ContentVersionRef?) async throws -> ResourceRead {
        guard let recycler = port as? any ResourceRecyclingPort else { throw CoreResourceFailure.invalidInput }
        let read = try await Self.io { try recycler.inspectRecycledResource(expected, version: version) }
        try qualify(read.snapshot, recycled: true)
        guard read.snapshot.metadata.reference == expected, read.content.reference.object == expected.object,
              read.content.reference == (version ?? read.snapshot.content.reference) else { throw CoreResourceFailure.invalidInput }
        return read
    }

    func requireActive(_ witness: ResourceLifecycleWitness) throws { try port.requireActiveLifecycle(witness) }

    @discardableResult func finishSave(_ operation: CoreResourceSaveOperation) async -> Bool {
        await runAsync {
            let object = operation.object
            guard var submission = self.pending[object], submission.prepared.reference == operation.request,
                  self.processing.contains(object), !submission.started else { throw CoreResourceFailure.unresolvedRequest }
            submission.started = true
            self.pending[object] = submission
            defer { self.processing.remove(object) }
            try await self.commit(object)
        }
    }

    @discardableResult func resolve(_ object: ObjectRef) async -> Bool {
        await runAsync {
            guard let pending = self.pending[object] else { throw CoreResourceFailure.invalidInput }
            guard self.processing.insert(object).inserted else { throw CoreResourceFailure.unresolvedRequest }
            defer { self.processing.remove(object) }
            let port = self.port, reference = pending.prepared.reference
            if let outcome = try await Self.io({ try port.resolveResource(reference) }) { try self.accept(outcome, object: object) }
            else { self.messageKey = "core.tasks.notRecorded" }
        }
    }

    @discardableResult func retry(_ object: ObjectRef) async -> Bool {
        await runAsync {
            guard let pending = self.pending[object] else { throw CoreResourceFailure.invalidInput }
            guard self.processing.insert(object).inserted else { throw CoreResourceFailure.unresolvedRequest }
            defer { self.processing.remove(object) }
            let port = self.port, reference = pending.prepared.reference
            if let outcome = try await Self.io({ try port.resolveResource(reference) }) {
                try self.accept(outcome, object: object)
            } else { try await self.commit(object) }
        }
    }

    @discardableResult func refresh() -> Bool {
        run {
            try self.load(after: nil)
            if let editing, (try? self.readRecycled(.reference(editing))) != nil {
                self.holdDraft(editing); self.onLifecycleRead?(editing, false)
            }
        }
    }
    @discardableResult func loadMore() -> Bool {
        run { if let next = self.next { try self.load(after: next) } }
    }
    @discardableResult func refreshAfterPublication() -> Bool {
        defer { onConfirmedContentChange?() }
        return refresh()
    }

    @discardableResult func discardCreator() -> Bool {
        run {
            let references = self.pending.filter {
                if case .creator(let id, _) = $0.value.origin { return id == self.creator.id }; return false
            }.map(\.key)
            guard references.allSatisfy(self.canAbandonPending) else { throw CoreResourceFailure.unresolvedRequest }
            references.forEach { self.pending.removeValue(forKey: $0) }
            self.creator = CoreResourceCreateDraft()
            self.creatorIsHeld = false
        }
    }

    @discardableResult func discard(_ object: ObjectRef) -> Bool {
        run {
            if self.pending[object] != nil {
                guard self.canAbandonPending(object) else { throw CoreResourceFailure.unresolvedRequest }
                self.pending.removeValue(forKey: object)
            }
            self.heldDrafts.remove(object)
            self.drafts.removeValue(forKey: object)
            if self.editing == object { self.editing = nil }
        }
    }

    func prepareToClose() -> Bool {
        if hasPendingRequests { messageKey = "core.tasks.uncertain"; return false }
        if creatorIsHeld || !heldDrafts.isEmpty || creator.isDirty || drafts.values.contains(where: \.isDirty) {
            messageKey = "core.tasks.unsaved"; return false
        }
        return true
    }

    private func register(_ prepared: CoreResourcePrepared, origin: CoreResourceOrigin,
                          command: CoreCommandSubmission?) throws -> CoreResourceSaveOperation {
        let object = prepared.metadata.reference.object
        try LibraryScope(library: library).validate(object)
        guard pending[object] == nil else { throw CoreResourceFailure.unresolvedRequest }
        pending[object] = .init(prepared: prepared, origin: origin, command: command)
        processing.insert(object)
        return .init(object: object, request: prepared.reference)
    }

    private func commit(_ object: ObjectRef) async throws {
        guard var submission = pending[object] else { throw CoreResourceFailure.invalidInput }
        if submission.request == nil {
            let prepared = submission.prepared, port = self.port
            submission.request = try await Self.io { try prepared.staged(using: port) }
            pending[object] = submission
        }
        guard let request = submission.request else { throw CoreResourceFailure.invalidInput }
        let port = self.port
        let result = try await Self.io { try port.commitResource(request) }
        try accept(result, object: object)
    }

    private func accept(_ outcome: CommitOutcome<ResourceSnapshot>, object: ObjectRef) throws {
        guard let submission = pending[object] else { throw CoreResourceFailure.invalidInput }
        let output: ResourceSnapshot
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == submission.prepared.reference else { throw CoreResourceFailure.invalidInput }
            output = receipt.output
        case .noChange(let receipt):
            guard receipt.request == submission.prepared.reference else { throw CoreResourceFailure.invalidInput }
            output = receipt.output
        case .indeterminate(let reference):
            guard reference == submission.prepared.reference else { throw CoreResourceFailure.invalidInput }
            throw CoreResourceFailure.unresolvedRequest
        case .rejected:
            // 明确拒绝没有发布本次变更；保留草稿及旧CAS，让用户选择放弃后重读。
            pending.removeValue(forKey: object)
            throw CoreResourceFailure.rejected
        }
        try qualify(output, recycled: output.metadata.isRecycled)
        guard output.metadata.reference.object == object else { throw CoreResourceFailure.invalidInput }
        var feedback = "core.tasks.saved"
        if case .lifecycle(let prior, let edit) = submission.origin {
            guard output.content == prior.content, output.metadata.reference.revision == edit.newRevision,
                  output.metadata.isRecycled == edit.recycled, output.metadata.lifecycleRevision == edit.newRevision,
                  output.metadata.name == prior.metadata.name, output.metadata.notes == prior.metadata.notes,
                  output.metadata.createdAt == prior.metadata.createdAt, output.metadata.modifiedAt == edit.modifiedAt else {
                throw CoreResourceFailure.invalidInput
            }
            feedback = edit.recycled ? "resources.recycled.saved" : "resources.restored.saved"
        } else if output.metadata.isRecycled { throw CoreResourceFailure.invalidInput }
        if case .noChange = outcome {} else { onConfirmedContentChange?() }
        let current = try? readTarget(.reference(object))
        let archived = current == nil && (try? readRecycled(.reference(object))) != nil
        if let current, current.metadata.lifecycleRevision == output.metadata.lifecycleRevision {
            finish(submission.origin, saved: output)
        } else { finishUnavailable(submission.origin, object: object) }
        if case .lifecycle = submission.origin { onLifecycleRead?(object, current != nil) }
        else if archived { onLifecycleRead?(object, false) }
        if let command = submission.command { commandBuffer.acknowledge(command) }
        pending.removeValue(forKey: object)
        let refreshed = refresh()
        if showsRecycled { _ = listRecycled() }
        messageKey = refreshed && (current != nil || archived) ? feedback : "core.tasks.savedRefreshFailed"
    }

    private func finish(_ origin: CoreResourceOrigin, saved: ResourceSnapshot) {
        switch origin {
        case .creator(let id, let generation):
            if creator.id == id, creator.generation == generation { creator = CoreResourceCreateDraft() }
        case .editor(let object, let id, let generation, let sourceID):
            if let draft = drafts[object], draft.id == id, !heldDrafts.contains(object) {
                draft.acknowledge(saved, generation: generation, sourceID: sourceID)
            }
        case .lifecycle: break
        }
    }

    private func finishUnavailable(_ origin: CoreResourceOrigin, object: ObjectRef) {
        switch origin {
        case .creator(let id, let generation) where creator.id == id:
            if creator.generation == generation { creator = CoreResourceCreateDraft() }
            else { creatorIsHeld = true }
        case .editor(let reference, let id, let generation, _) where drafts[reference]?.id == id && drafts[reference]?.generation == generation:
            drafts.removeValue(forKey: object)
        default: break
        }
        holdDraft(object)
    }

    private func holdDraft(_ object: ObjectRef) {
        if drafts[object]?.isDirty == true { heldDrafts.insert(object) }
        else if !heldDrafts.contains(object) { drafts.removeValue(forKey: object) }
        if editing == object { editing = nil }
    }

    private func load(after cursor: ObjectID?) throws {
        let page = try port.listResources(limit: 100, after: cursor)
        try page.items.forEach { try qualify($0) }
        if cursor == nil { items = page.items; listGeneration = UUID() }
        else {
            let known = Set(items.map { $0.metadata.reference.object })
            items += page.items.filter { !known.contains($0.metadata.reference.object) }
        }
        next = page.next
    }

    private func qualify(_ value: ResourceSnapshot, recycled: Bool = false) throws {
        try LibraryScope(library: library).validate(value.metadata.reference.object)
        guard value.metadata.isRecycled == recycled else { throw ResourceValidation.unavailableLifecycle }
        guard value.metadata.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
    }

    nonisolated private static func io<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        let task = Task.detached(priority: .userInitiated, operation: work)
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    private func runAsync(_ action: () async throws -> Void) async -> Bool {
        do { try await action(); return true }
        catch { return run { throw error } }
    }

    private func run(_ action: () throws -> Void) -> Bool {
        do { try action(); return true }
        catch {
            switch error {
            case CoreResourceFailure.unresolvedRequest: messageKey = "core.tasks.uncertain"
            case CoreResourceFailure.rejected: messageKey = "core.tasks.conflict"
            default: messageKey = "core.tasks.failed"
            }
            return false
        }
    }
}
