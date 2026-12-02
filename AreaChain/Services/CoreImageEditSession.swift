import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

enum CoreImageEditSessionFailure: Error, Equatable { case busy, invalidInput, conflictingDraft, pending }
enum CoreImageEditPhase { case idle, reading, rendering, preparing, publishing, recovering }

/// 固定源草稿与派生预览独立于保存；只有明确保存动作才进入共享输出journal。
@MainActor @Observable final class CoreImageEditSession {
    private var resources: any ResourcePersistencePort
    let library: LibraryID
    let commandBuffer: CoreCommandBuffer
    let budget: CoreImageRenderBudget
    private(set) var drafts: [ContentVersionRef: CoreImageEditDraft] = [:]
    private(set) var selected: ContentVersionRef?
    private(set) var phase: CoreImageEditPhase = .idle
    private(set) var messageKey = "image.edit.ready" { didSet { onFeedback?(messageKey) } }
    @ObservationIgnored var onFeedback: ((String) -> Void)?
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    @ObservationIgnored private var renderWork: Task<CoreImageEditOutput, Error>?
    @ObservationIgnored private let renderer: @Sendable (ImageEditDefinition, ResourceVersionRead, CoreImageRenderBudget) throws -> CoreImageEditOutput
    @ObservationIgnored private(set) var publications: CoreImageEditPublication?
    @ObservationIgnored var hasConflictingResourceDraft: ((ObjectRef) -> Bool)?
    @ObservationIgnored var onSaved: ((ResourceSnapshot, CoreImageEditSubmission?, CoreResourceCleanDraftStamp?) -> Bool)?
    @ObservationIgnored var captureCleanResourceDraft: ((ObjectRef) -> CoreResourceCleanDraftStamp?)?
    @ObservationIgnored var onRevealDraft: ((CoreImageEditDraft) -> Void)?
    private var pendingSaves: [CommitRequestRef: CoreImageEditPendingSave] = [:]
    @ObservationIgnored private(set) var draftPersistence: CoreImageEditDraftPersistence?
    private(set) var storedDrafts: [ImageEditDraftSnapshot] = []
    private(set) var nextDraft: ImageEditDraftID?
    private(set) var draftListGeneration = UUID()
    private(set) var savedItems: [ImageEditSnapshot] = []
    private(set) var originSnapshot: ImageEditSnapshot?
    private(set) var nextSaved: CommitRequestRef?
    private(set) var savedListGeneration = UUID()
    @ObservationIgnored private var draftWrites: [ImageEditDraftRef: Task<Void, Never>] = [:]
    private var failedDraftWrites: Set<ImageEditDraftRef> = []
    private(set) var draftPersistenceMessage = "image.edit.draft.ready"
    private var viewGeneration = UUID()
    private(set) var isRetired = false

    var activeDraft: CoreImageEditDraft? { selected.flatMap { drafts[$0] } }
    var isBusy: Bool { work != nil }
    var hasDraftPersistenceWork: Bool { !draftWrites.isEmpty }
    var activeDraftPersistenceWork: Task<Void, Never>? { activeDraft.flatMap { draftWrites[$0.reference] } }
    init(resources: any ResourcePersistencePort, library: LibraryID, commandBuffer: CoreCommandBuffer,
         budget: CoreImageRenderBudget = .init(maximumPixels: 24_000_000, maximumDimension: 12000),
         publications: CoreImageEditPublication? = nil, draftPersistence: CoreImageEditDraftPersistence? = nil,
         renderer: @escaping @Sendable (ImageEditDefinition, ResourceVersionRead, CoreImageRenderBudget) throws -> CoreImageEditOutput = {
             try CoreImageEditRenderer().render($0, input: $1, budget: $2)
         }) {
        self.resources = resources; self.library = library; self.commandBuffer = commandBuffer
        self.budget = budget; self.publications = publications; self.renderer = renderer; self.draftPersistence = draftPersistence
    }
    nonisolated static func ownsCommandInput(_ text: String) -> Bool { CoreImageEditCommandParameters.ownsInput(text) }
    func captureCommandInput() {
        guard Self.ownsCommandInput(commandBuffer.text) else { return }
        activeDraft?.captureCommand(commandBuffer.capture(commandBuffer.text))
    }
    func replaceResources(_ resources: any ResourcePersistencePort) { self.resources = resources }
    func open(_ reference: ContentVersionRef, command: CoreCommandSubmission? = nil) throws {
        guard !isBusy else { throw CoreImageEditSessionFailure.busy }
        guard reference.object.library == library else { throw CoreImageEditSessionFailure.invalidInput }
        let generation = UUID(); viewGeneration = generation; phase = .reading; messageKey = "image.edit.processing"
        let loader = CoreImageEditSourceLoader(resources: resources), budget = self.budget
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil; self.phase = .idle }
            do {
                let source = try await Task.detached { try loader.open(reference, budget: budget) }.value
                guard self.viewGeneration == generation else { return }
                if self.drafts[reference] == nil {
                    let draft = try CoreImageEditDraft(source: reference, originalSize: source.normalizedSize, baseline: source.baseline)
                    self.drafts[reference] = draft; self.observeDraft(draft)
                }
                self.selected = reference; self.messageKey = "image.edit.ready"
                if let draft = self.activeDraft { self.onRevealDraft?(draft) }
                if let command { self.commandBuffer.acknowledge(command) }
            } catch {
                guard self.viewGeneration == generation else { return }; self.messageKey = "image.edit.failed"
            }
        }
    }
    func reportChange() { messageKey = "image.edit.changed" }

    func requireWritableDraft(_ draft: CoreImageEditDraft) throws {
        try resources.requireActiveLifecycle(.init(draft.baseline.metadata))
    }
    func preview(command: CoreCommandSubmission? = nil) throws {
        guard !isBusy else { throw CoreImageEditSessionFailure.busy }
        guard let draft = activeDraft else { throw CoreImageEditSessionFailure.invalidInput }
        let submission = try draft.submission(), generation = viewGeneration
        let resources = self.resources, renderer = self.renderer, budget = self.budget
        phase = .rendering; messageKey = "image.edit.processing"
        let render = Task.detached {
            let witness = ResourceLifecycleWitness(submission.baseline.metadata)
            try resources.requireActiveLifecycle(witness)
            let input = try resources.openResourceVersion(submission.definition.source)
            try resources.requireActiveLifecycle(witness)
            return try renderer(submission.definition, input, budget)
        }
        renderWork = render
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil; self.renderWork = nil; self.phase = .idle }
            do {
                let output = try await render.value
                try resources.requireActiveLifecycle(.init(submission.baseline.metadata))
                guard self.viewGeneration == generation, self.selected == submission.definition.source else { return }
                guard draft.acceptPreview(output, submission: submission) else { self.messageKey = "image.edit.changed"; return }
                self.messageKey = "image.edit.preview.ready"
                if let command { self.commandBuffer.acknowledge(command) }
            } catch {
                guard self.viewGeneration == generation, draft.generation == submission.generation else { return }
                self.messageKey = "image.edit.failed"
            }
        }
    }
    func save(mode: CoreImageEditSaveMode, format: ImageOutputEncoding, name: String? = nil,
              command: CoreCommandSubmission? = nil) throws {
        guard !isBusy else { throw CoreImageEditSessionFailure.busy }
        guard let publications, let draft = activeDraft else { throw CoreImageEditSessionFailure.invalidInput }
        guard !pendingSaves.values.contains(where: { $0.operation.submission.draftID == draft.id }),
              draftPersistence?.ownsMarker(draft.reference, expectedRevision: draft.persisted?.revision) != true else {
            throw CoreImageEditSessionFailure.pending
        }
        if mode == .newVersion, hasConflictingResourceDraft?(draft.source.object) == true { throw CoreImageEditSessionFailure.conflictingDraft }
        var operation = try CoreImageEditSavePreparation.operation(draft.submission(), mode: mode, format: format, name: name, at: .now)
        if mode == .newVersion { operation.editorStamp = captureCleanResourceDraft?(draft.source.object) }
        let draftStamp = try draftPersistence?.reserveSubmission(draft)
        if let draftStamp {
            let frozen = operation.submission
            operation.submission = .init(id: frozen.id, draftID: frozen.draftID, generation: frozen.generation,
                definition: frozen.definition, baseline: frozen.baseline, draftStamp: draftStamp)
        }
        let draftWrite = draftStamp == nil ? nil : enqueueDraftWrite(draft)
        let preview = draft.preview?.definition == operation.submission.definition ? draft.preview : nil
        pendingSaves[operation.reference] = .init(operation: operation, command: command, rendered: preview)
        phase = .preparing; messageKey = "image.edit.processing"
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil; self.phase = .idle }
            do {
                await draftWrite?.value
                if let draftStamp, self.draftPersistence?.isConfirmed(draftStamp) != true {
                    throw CoreImageEditDraftFailure.uncertain
                }
                let output = try await self.renderForSave(operation)
                _ = try await publications.prepare(operation, rendered: output)
                self.phase = .publishing
                guard let saved = try await publications.publish(operation.reference, retry: true,
                    expectedInput: CoreImageEditPublication.input(operation, rendered: output)) else { throw CoreImageEditPublicationFailure.uncertain }
                try await self.acceptSaved(saved, reference: operation.reference)
            } catch { self.saveFailed(error, reference: operation.reference) }
        }
    }
    private func renderForSave(_ operation: CoreImageEditSaveOperation) async throws -> CoreImageEditOutput {
        guard var pending = pendingSaves[operation.reference] else { throw CoreImageEditSessionFailure.invalidInput }
        let witness = ResourceLifecycleWitness(operation.submission.baseline.metadata)
        try resources.requireActiveLifecycle(witness)
        if let output = pending.rendered { return output }
        let resources = self.resources, renderer = self.renderer, budget = self.budget
        let output = try await Task.detached {
            let input = try resources.openResourceVersion(operation.submission.definition.source)
            try resources.requireActiveLifecycle(witness)
            return try renderer(operation.submission.definition, input, budget)
        }.value
        try resources.requireActiveLifecycle(witness)
        pending.rendered = output; pendingSaves[operation.reference] = pending
        return output
    }
    private func acceptSaved(_ saved: ResourceSnapshot, reference: CommitRequestRef) async throws {
        let pending = pendingSaves[reference]
        let resources = self.resources
        let target = saved.metadata.reference.object
        let current = try? await Task.detached { try resources.readResource(target) }.value
        if let pending, current == saved,
           let draft = drafts[pending.operation.submission.definition.source], draft.id == pending.operation.submission.draftID {
            let original: Bool
            switch pending.operation.target {
            case .updateExisting: original = true
            case .createCopy: original = false
            }
            // 发布成功事实不因本机草稿同步失败而降成未知；旧CAS/新输入留待明确处理。
            try? draft.acknowledge(saved, submission: pending.operation.submission, updatesOriginal: original)
        }
        var markerRecovered = true
        if pending == nil, let output = publications?.snapshots[reference], output.input.draftStamp != nil {
            do { try await recoverDraftMarker(output, saved: saved) }
            catch { markerRecovered = false }
        }
        pendingSaves.removeValue(forKey: reference)
        if let snapshot = publications?.snapshots[reference] {
            savedItems = savedItems.map { $0.reference == reference ? snapshot : $0 }
        }
        messageKey = markerRecovered ? "image.edit.saved" : "image.edit.savedDraftConflict"
        if let command = pending?.command { commandBuffer.acknowledge(command) }
        if onSaved?(saved, pending?.operation.submission, pending?.operation.editorStamp) == false {
            messageKey = "core.tasks.savedRefreshFailed"
        }
    }
    func adoptOutput(_ reference: CommitRequestRef, command: CoreCommandSubmission? = nil) throws {
        guard !isBusy, let publications, let persistence = draftPersistence, let draft = activeDraft,
              let original = draft.persisted else { throw CoreImageEditSessionFailure.conflictingDraft }
        guard draft.isDurable || persistence.ownsMarker(draft.reference, expectedRevision: original.revision) else {
            throw CoreImageEditSessionFailure.conflictingDraft
        }
        let generation = draft.generation, resources = self.resources
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil }
            do {
                guard let saved = try await publications.publish(reference, retry: false),
                      let output = publications.snapshots[reference] else { throw CoreImageEditDraftFailure.conflict }
                let current = try await Task.detached { try resources.readResource(saved.metadata.reference.object) }.value
                let stored = try await persistence.read(draft.reference)
                let ownsMarker = persistence.ownsMarker(draft.reference, expectedRevision: original.revision)
                let body = try draft.body()
                guard current == saved, stored == original || persistence.confirmedMarker(stored, expectedRevision: original.revision),
                      draft.generation == generation, draft.persisted == original, body == original.body || ownsMarker else {
                    throw CoreImageEditDraftFailure.conflict
                }
                try await self.persistMarker(draft, readOnly: current != saved) { try $0.adoptOutputBaseline(output, saved: saved) }
                self.messageKey = "image.edit.baselineAdopted"
                if let command { self.commandBuffer.acknowledge(command) }
            } catch { self.draftFailure(error) }
        }
    }
    private func persistMarker(_ draft: CoreImageEditDraft, readOnly: Bool = false, mutation: (CoreImageEditDraft) throws -> Void) async throws {
        guard let persistence = draftPersistence, let original = draft.persisted else { throw CoreImageEditDraftFailure.conflict }
        let body = try draft.body()
        guard body == original.body || persistence.ownsMarker(draft.reference, expectedRevision: original.revision) else {
            throw CoreImageEditDraftFailure.conflict
        }
        let candidate = CoreImageEditDraft(restoring: original)
        try mutation(candidate)
        try persistence.beginMarkerSave(candidate); try await persistence.save(candidate, markerReadOnly: readOnly)
        try draft.installMarker(from: candidate, expected: original)
        failedDraftWrites.remove(draft.reference)
        if !draft.isDurable { _ = enqueueDraftWrite(draft) }
    }
    private func recoverDraftMarker(_ output: ImageEditSnapshot, saved: ResourceSnapshot) async throws {
        guard let persistence = draftPersistence, let stamp = output.input.draftStamp,
              let stored = try await persistence.read(stamp.reference) else { throw CoreImageEditDraftFailure.conflict }
        let resources = self.resources
        let current = try await Task.detached { try resources.readResource(saved.metadata.reference.object) }.value
        let local = drafts.values.first { $0.reference == stamp.reference }
        let draft = local ?? CoreImageEditDraft(restoring: stored)
        let recordedMarker = persistence.confirmedMarker(stored, expectedRevision: draft.persisted?.revision)
        guard current == saved || recordedMarker else { throw CoreImageEditDraftFailure.conflict }
        guard stored.body.definition.source == output.input.definition.source else { throw CoreImageEditDraftFailure.conflict }
        if stored.body.publishedGeneration == stamp.generation,
           stored.body.history.publishedOperations == output.input.definition.operations,
           local == nil || local?.persisted == stored {
            _ = persistence.confirmMarker(stored); return
        }
        let ownMarker = persistence.ownsMarker(stamp.reference, expectedRevision: draft.persisted?.revision)
        guard stored.stamp == stamp || persistence.confirmedMarker(stored, expectedRevision: draft.persisted?.revision),
              draft.persisted?.revision == stored.revision || ownMarker,
              !persistence.hasPending(stamp.reference) || ownMarker else { throw CoreImageEditDraftFailure.conflict }
        try await persistMarker(draft, readOnly: current != saved) { try $0.recoverExactSavepoint(output, saved: saved) }
    }
    private func saveFailed(_ error: Error, reference: CommitRequestRef) {
        if error as? CoreImageEditPublicationFailure == .rejected || error as? CoreImageEditPublicationFailure == .identityMismatch {
            pendingSaves.removeValue(forKey: reference); messageKey = "image.edit.rejected"
        } else if publications?.isProtected(reference) != true {
            pendingSaves.removeValue(forKey: reference); messageKey = "image.edit.failed"
        } else { messageKey = "image.edit.uncertain" }
    }
    func recover(_ reference: CommitRequestRef, retry: Bool, command: CoreCommandSubmission? = nil) throws {
        guard !isBusy else { throw CoreImageEditSessionFailure.busy }
        guard let publications, reference.library == library else { throw CoreImageEditSessionFailure.invalidInput }
        phase = .recovering; messageKey = "image.edit.processing"
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil; self.phase = .idle }
            do {
                let saved: ResourceSnapshot?
                let expected: ImageEditPreparationInput?
                if let pending = self.pendingSaves[reference], let output = pending.rendered {
                    expected = try CoreImageEditPublication.input(pending.operation, rendered: output)
                } else { expected = nil }
                do { saved = try await publications.publish(reference, retry: retry, expectedInput: expected) }
                catch CoreImageEditPublicationFailure.notPrepared {
                    guard retry, let pending = self.pendingSaves[reference], let output = pending.rendered else {
                        self.messageKey = "image.edit.notRecorded"; return
                    }
                    _ = try await publications.prepare(pending.operation, rendered: output)
                    saved = try await publications.publish(reference, retry: true,
                        expectedInput: CoreImageEditPublication.input(pending.operation, rendered: output))
                }
                guard let saved else { self.messageKey = "image.edit.notRecorded"; return }
                try await self.acceptSaved(saved, reference: reference)
                if let command { self.commandBuffer.acknowledge(command) }
            } catch { self.saveFailed(error, reference: reference) }
        }
    }
    func listSaved(more: Bool = false, expectedGeneration: UUID? = nil, command: CoreCommandSubmission? = nil) throws {
        guard !isBusy else { throw CoreImageEditSessionFailure.busy }
        guard let publications, !more || nextSaved != nil,
              expectedGeneration == nil || expectedGeneration == savedListGeneration else { throw CoreImageEditSessionFailure.invalidInput }
        let after = more ? nextSaved : nil, generation = UUID()
        savedListGeneration = generation; messageKey = "image.edit.processing"
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil }
            do {
                let page = try await publications.page(after: after)
                guard self.savedListGeneration == generation else { return }
                self.savedItems = more ? self.savedItems + page.items : page.items; self.nextSaved = page.next
                self.messageKey = "image.edit.ready"
                if let command { self.commandBuffer.acknowledge(command) }
            } catch { self.messageKey = "image.edit.failed" }
        }
    }
    func showOrigin(_ output: ContentVersionRef, command: CoreCommandSubmission? = nil) throws {
        guard !isBusy else { throw CoreImageEditSessionFailure.busy }
        guard let publications, output.object.library == library else { throw CoreImageEditSessionFailure.invalidInput }
        originSnapshot = nil; messageKey = "image.edit.processing"
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil }
            do {
                self.originSnapshot = try await publications.origin(of: output)
                self.messageKey = self.originSnapshot == nil ? "image.edit.origin.none" : "image.edit.origin.ready"
                if let command { self.commandBuffer.acknowledge(command) }
            } catch { self.messageKey = "image.edit.failed" }
        }
    }
    func persistDraft(command: CoreCommandSubmission? = nil) throws {
        guard !isBusy else { throw CoreImageEditSessionFailure.busy }
        guard let draft = activeDraft, draftPersistence != nil else { throw CoreImageEditSessionFailure.invalidInput }
        try requireWritableDraft(draft)
        captureCommandInput()
        failedDraftWrites.remove(draft.reference)
        let write = enqueueDraftWrite(draft)
        messageKey = "image.edit.processing"
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil }
            await write?.value
            self.messageKey = draft.isDurable ? "image.edit.draft.saved" : self.draftPersistenceMessage
            if draft.isDurable, let command { self.commandBuffer.acknowledge(command) }
        }
    }
    func listDrafts(more: Bool = false, expectedGeneration: UUID? = nil, command: CoreCommandSubmission? = nil) throws {
        guard !isBusy else { throw CoreImageEditSessionFailure.busy }
        guard let persistence = draftPersistence, !more || nextDraft != nil,
              expectedGeneration == nil || expectedGeneration == draftListGeneration else { throw CoreImageEditSessionFailure.invalidInput }
        let cursor = more ? nextDraft : nil, generation = UUID()
        draftListGeneration = generation; messageKey = "image.edit.processing"
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil }
            do {
                let page = try await persistence.page(after: cursor)
                guard self.draftListGeneration == generation else { return }
                self.storedDrafts = more ? self.storedDrafts + page.items : page.items; self.nextDraft = page.next
                self.messageKey = "image.edit.ready"
                if let command { self.commandBuffer.acknowledge(command) }
            } catch { self.draftFailure(error) }
        }
    }
    func restoreDraft(_ reference: ImageEditDraftRef, command: CoreCommandSubmission? = nil) throws {
        guard !isBusy else { throw CoreImageEditSessionFailure.busy }
        guard reference.library == library, let persistence = draftPersistence else { throw CoreImageEditSessionFailure.invalidInput }
        let generation = UUID(); viewGeneration = generation
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil }
            do {
                guard let stored = try await persistence.read(reference), self.viewGeneration == generation else { return }
                let source = stored.body.definition.source
                if let existing = self.drafts[source] {
                    guard existing.reference == reference, existing.isDurable else { throw CoreImageEditDraftFailure.conflict }
                }
                let draft = CoreImageEditDraft(restoring: stored)
                self.drafts[source] = draft; self.observeDraft(draft); self.selected = source; self.messageKey = "image.edit.ready"
                self.onRevealDraft?(draft)
                if let command { self.commandBuffer.acknowledge(command) }
            } catch {
                guard self.viewGeneration == generation else { return }; self.draftFailure(error)
            }
        }
    }
    func restoreCommand(replacing command: CoreCommandSubmission? = nil) throws {
        guard commandBuffer.text.isEmpty || command.map(commandBuffer.matches) == true,
              let value = activeDraft?.command else { throw CoreImageEditSessionFailure.conflictingDraft }
        commandBuffer.text = value.text
    }
    private func draftFailure(_ error: Error) {
        switch error as? CoreImageEditDraftFailure {
        case .conflict: messageKey = "image.edit.draft.conflict"
        case .uncertain: messageKey = "image.edit.uncertain"
        default: messageKey = "image.edit.failed"
        }
    }
    func discardSelected() throws {
        guard !isBusy, let selected, let draft = drafts[selected],
              !pendingSaves.values.contains(where: { $0.operation.submission.draftID == draft.id }) else { throw CoreImageEditSessionFailure.pending }
        guard let persistence = draftPersistence else {
            guard draft.persisted == nil else { throw CoreImageEditSessionFailure.pending }
            drafts.removeValue(forKey: selected); self.selected = nil; viewGeneration = UUID(); return
        }
        let generation = draft.generation, write = draftWrites[draft.reference]
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil }
            do {
                await write?.value
                guard draft.generation == generation else { throw CoreImageEditDraftFailure.conflict }
                try await persistence.remove(draft)
                self.drafts.removeValue(forKey: selected)
                if self.selected == selected { self.selected = nil; self.viewGeneration = UUID() }
                self.messageKey = "image.edit.ready"
            } catch { self.draftFailure(error) }
        }
    }
    func closeEditor() {
        if let draft = activeDraft { _ = enqueueDraftWrite(draft) }
        invalidatePresentationIntent(); renderWork?.cancel(); selected = nil
    }
    func invalidatePresentationIntent() { viewGeneration = UUID() }
    private func observeDraft(_ draft: CoreImageEditDraft) {
        draft.onInputChanged = { [weak self, weak draft] in
            guard let self, let draft else { return }; _ = self.enqueueDraftWrite(draft)
        }
        _ = enqueueDraftWrite(draft)
    }
    @discardableResult private func enqueueDraftWrite(_ draft: CoreImageEditDraft) -> Task<Void, Never>? {
        guard !isRetired else { return nil }
        if let current = draftWrites[draft.reference] { return current }
        guard let persistence = draftPersistence, !draft.isDurable || persistence.hasReserved(draft.reference),
              !failedDraftWrites.contains(draft.reference) else { return nil }
        do { try persistence.beginSave(draft) }
        catch { failedDraftWrites.insert(draft.reference); draftPersistenceMessage = "image.edit.draft.failed"; return nil }
        draftPersistenceMessage = "image.edit.draft.saving"
        let write = Task { [weak self] in
            guard let self else { return }; defer { self.draftWrites.removeValue(forKey: draft.reference) }
            do {
                repeat {
                    try await persistence.save(draft)
                    if !draft.isDurable || persistence.hasReserved(draft.reference) { try persistence.beginSave(draft) }
                } while !draft.isDurable || persistence.hasReserved(draft.reference)
                self.draftPersistenceMessage = "image.edit.draft.saved"
            } catch {
                self.failedDraftWrites.insert(draft.reference)
                self.draftPersistenceMessage = error as? CoreImageEditDraftFailure == .conflict
                    ? "image.edit.draft.conflict" : "image.edit.draft.failed"
            }
        }
        draftWrites[draft.reference] = write
        return write
    }
    func flushDrafts() async -> Bool {
        for draft in drafts.values {
            failedDraftWrites.remove(draft.reference)
            await enqueueDraftWrite(draft)?.value
        }
        return drafts.values.allSatisfy(\.isDurable)
    }
    func prepareToClose() -> Bool {
        for draft in drafts.values where !draft.isDurable { _ = enqueueDraftWrite(draft) }
        guard !isBusy, pendingSaves.isEmpty, draftWrites.isEmpty, draftPersistence?.hasUnresolvedWrites != true,
              !drafts.values.contains(where: { !$0.isDurable && (draftPersistence != nil || $0.isDirty || $0.hasUnacknowledgedInput) }) else {
            messageKey = "image.edit.unsaved"; return false
        }
        return true
    }
}

extension CoreImageEditSession {
    var pendingOutputs: [CoreImageEditPendingProjection] {
        pendingSaves.values.map { .init(operation: $0.operation) }.sorted {
            $0.reference.request.rawValue.uuidString < $1.reference.request.rawValue.uuidString
        }
    }
    var pendingReferences: [CommitRequestRef] {
        pendingSaves.keys.sorted { $0.request.rawValue.uuidString < $1.request.rawValue.uuidString }
    }
}

extension CoreImageEditSession {
    func retire() {
        isRetired = true
        viewGeneration = UUID()
    }
}

private struct CoreImageEditPendingSave {
    let operation: CoreImageEditSaveOperation
    let command: CoreCommandSubmission?
    var rendered: CoreImageEditOutput?
}
