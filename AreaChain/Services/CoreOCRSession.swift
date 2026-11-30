import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

/// 普通QA资料库的逐页识别会话；原结果/修订分开保存，不执行任何默认写入目标。
@MainActor @Observable final class CoreOCRSession {
    private var port: any OCRPersistencePort
    private var resources: any ResourcePersistencePort
    let library: LibraryID
    let commandBuffer: CoreCommandBuffer
    let outputs: CoreOCROutputs?
    private let copyText: ((String) throws -> Void)?
    private var isCopying = false
    private(set) var isRetired = false
    var canCopy: Bool { !isRetired && copyText != nil }
    private(set) var jobs: [OCRJobRef: OCRJobSnapshot] = [:]
    private(set) var listed: [OCRJobRef] = []
    private(set) var next: InvocationID?
    private(set) var visibleSource: ContentVersionRef?
    private(set) var selected: OCRJobRef?
    private(set) var selectedOrdinal = 0
    private var selectionGeneration = UUID()
    var selectionSource: CoreOCRSelectionSource? {
        selected.map { .init(job: $0, ordinal: selectedOrdinal, generation: selectionGeneration) }
    }
    var readOperationID: UUID { viewGeneration }
    private(set) var completedReadOperation: UUID?
    private(set) var drafts: [CoreOCRDraftKey: CoreOCRTextDraft] = [:]
    private(set) var pending: [OCRJobRef: CoreOCRPending] = [:]
    private(set) var phase: CoreOCRPhase = .idle
    private(set) var workingJob: OCRJobRef?
    private(set) var messageKey = "ocr.ready"
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    @ObservationIgnored private var cancellation: CoreOCRCancellation?
    @ObservationIgnored var onReveal: ((OCRInputPage) -> Void)?
    private var viewGeneration = UUID()
    private var listGeneration = UUID()
    var listSource: CoreOCRListSource? {
        visibleSource.map { .init(source: $0, generation: listGeneration, cursor: next) }
    }
    private var completionCommands: [OCRJobRef: CoreCommandSubmission] = [:]
    private var outputCommands: [CommitRequestRef: CoreCommandSubmission] = [:]
    var activeJob: OCRJobSnapshot? { selected.flatMap { jobs[$0] } }
    var isBusy: Bool { work != nil || isCopying }
    var canCancel: Bool { cancellation != nil && (phase == .preparing || phase == .recognizing) }
    var pendingJobs: [OCRJobRef] { pending.keys.sorted { $0.invocation.rawValue.uuidString < $1.invocation.rawValue.uuidString } }

    init(port: any OCRPersistencePort, resources: any ResourcePersistencePort, library: LibraryID, commandBuffer: CoreCommandBuffer,
         outputs: CoreOCROutputs? = nil, copyText: ((String) throws -> Void)? = nil) {
        self.port = port; self.resources = resources; self.library = library; self.commandBuffer = commandBuffer; self.outputs = outputs
        self.copyText = copyText
    }
    func retire() { isRetired = true; outputs?.retire() }

    func copy(job: OCRJobRef, ordinal: Int) throws {
        guard !isRetired, !isCopying, let copyText else { throw CoreOCRSessionError.invalidInput }
        guard let value = jobs[job], value.pages.indices.contains(ordinal) else { throw CoreOCRSessionError.invalidInput }
        for page in value.definition.pages {
            try resources.requireActiveLifecycle(.init(object: page.source.object, revision: page.sourceLifecycleRevision))
        }
        let text = try draft(job: job, ordinal: ordinal).text
        isCopying = true
        defer { isCopying = false }
        try copyText(text)
    }

    func replace(port: any OCRPersistencePort, resources: any ResourcePersistencePort) { self.port = port; self.resources = resources }

    func start(sources: [ContentVersionRef], pages: CoreOCRPageSelection = .all, configuration: OCRConfiguration,
               command: CoreCommandSubmission? = nil, expectedSource: ResourceLifecycleWitness? = nil) throws {
        try requireIdle()
        guard !sources.isEmpty, sources.count <= 1000, Set(sources).count == sources.count else { throw CoreOCRSessionError.invalidInput }
        let inputs = try sources.map { source in
            try LibraryScope(library: library).validate(source.object)
            let witness: ResourceLifecycleWitness
            if let expectedSource, expectedSource.object == source.object { witness = expectedSource }
            else { witness = try resources.activeLifecycle(for: source.object) }
            try resources.requireActiveLifecycle(witness)
            return (source, witness)
        }
        let firstPage: Int
        switch pages {
        case .all: firstPage = 1
        case .explicit(let values):
            guard !values.isEmpty, values.count <= 1000, values.allSatisfy({ $0 > 0 }), Set(values).count == values.count else {
                throw CoreOCRSessionError.invalidInput
            }
            firstPage = values[0]
        }
        let initialInput = try OCRInputPage(source: sources[0], page: firstPage, sourceLifecycleRevision: inputs[0].1.revision)
        let reference = OCRJobRef(library: library, invocation: .fresh()), now = try Instant(Date())
        if let command { completionCommands[reference] = command }
        selected = reference; selectedOrdinal = 0; visibleSource = sources[0]; listed = []; next = nil
        viewGeneration = UUID(); listGeneration = UUID(); selectionGeneration = UUID()
        onReveal?(initialInput); messageKey = "ocr.preparing"; phase = .preparing; workingJob = reference
        let token = CoreOCRCancellation(); cancellation = token
        let port = self.resources
        work = Task { [weak self] in
            guard let self else { return }; defer { self.finishWork() }
            do {
                let pages = try await Self.io { try Self.inputs(inputs, selection: pages, resources: port, cancellation: token) }
                try token.check()
                let definition = try OCRJobDefinition(reference: reference, pages: pages, configuration: configuration, createdAt: now)
                let request = self.request(.create(definition, revision: .fresh()))
                guard try await self.commit(request, job: reference) else { return }
                try await self.process(reference, cancellation: token)
            } catch { self.report(error) }
        }
    }

    func resume(_ reference: OCRJobRef, command: CoreCommandSubmission? = nil) throws {
        try requireIdle(); try qualify(reference)
        guard pending[reference] == nil else { throw CoreOCRSessionError.pending }
        if let command { completionCommands[reference] = command }
        let token = CoreOCRCancellation(); cancellation = token; workingJob = reference
        messageKey = "ocr.preparing"; phase = .preparing
        work = Task { [weak self] in
            guard let self else { return }; defer { self.finishWork() }
            do {
                let value = try await self.read(reference)
                self.acceptRead(value)
                guard !value.isComplete else { self.messageKey = "ocr.complete"; self.acknowledgeCompletion(reference); return }
                if value.isStopped {
                    guard try await self.commit(self.edit(value, .resume), job: reference) else { return }
                }
                try await self.process(reference, cancellation: token)
            } catch { self.report(error) }
        }
    }

    @discardableResult func cancel() -> Bool {
        guard canCancel else { messageKey = isBusy ? "ocr.committing" : "ocr.ready"; return false }
        cancellation?.cancel(); messageKey = "ocr.cancelling"; return true
    }

    func showResults(source: ContentVersionRef, more: Bool = false) throws {
        try requireIdle(); try LibraryScope(library: library).validate(source.object)
        if more {
            guard visibleSource == source, next != nil else { throw CoreOCRSessionError.invalidInput }
        }
        visibleSource = source; selected = nil; selectedOrdinal = 0; selectionGeneration = UUID()
        if !more { listed = []; next = nil; listGeneration = UUID() }
        let generation = UUID(); viewGeneration = generation
        let port = self.port, cursor = more ? next : nil
        phase = .reading; messageKey = "ocr.loading"
        work = Task { [weak self] in
            guard let self else { return }; defer { self.finishWork() }
            do {
                let page = try await Self.io { try port.listOCRJobs(source: source, limit: 50, after: cursor) }
                guard self.viewGeneration == generation else { return }
                for item in page.items { try self.qualify(item.definition.reference); self.acceptRead(item) }
                if more { self.listed += page.items.map { $0.definition.reference }.filter { !self.listed.contains($0) } }
                else { self.listed = page.items.map { $0.definition.reference } }
                self.next = page.next; self.messageKey = self.listed.isEmpty ? "ocr.noResults" : "ocr.ready"
            } catch {
                guard self.viewGeneration == generation else { return }
                self.report(error)
            }
        }
    }

    func open(_ reference: OCRJobRef, command: CoreCommandSubmission? = nil) throws {
        try requireIdle(); try qualify(reference)
        let generation = UUID(); viewGeneration = generation; completedReadOperation = nil; phase = .reading; messageKey = "ocr.loading"
        work = Task { [weak self] in
            guard let self else { return }; defer { self.finishWork() }
            do {
                let value = try await self.read(reference)
                guard self.viewGeneration == generation else { return }
                self.acceptRead(value); self.selected = reference; self.selectedOrdinal = 0
                self.selectionGeneration = UUID(); self.completedReadOperation = generation
                self.changeVisibleSource(value.definition.pages[0].source)
                self.messageKey = value.isComplete ? "ocr.complete" : "ocr.stopped"
                if let command { self.commandBuffer.acknowledge(command) }
            } catch {
                guard self.viewGeneration == generation else { return }
                self.report(error)
            }
        }
    }

    func selectPage(job: OCRJobRef, ordinal: Int) throws {
        guard selected == job, let value = jobs[job], value.pages.indices.contains(ordinal) else { throw CoreOCRSessionError.invalidInput }
        viewGeneration = UUID(); selectionGeneration = UUID(); completedReadOperation = nil
        selectedOrdinal = ordinal; changeVisibleSource(value.pages[ordinal].input.source)
        messageKey = value.isComplete ? "ocr.complete" : "ocr.ready"
        onReveal?(value.pages[ordinal].input)
    }
    private func changeVisibleSource(_ source: ContentVersionRef) {
        if visibleSource != source { listed = []; next = nil; listGeneration = UUID() }
        visibleSource = source
    }
    func invalidateReadIntent() {
        viewGeneration = UUID(); selectionGeneration = UUID(); completedReadOperation = nil
    }

    func draft(job: OCRJobRef, ordinal: Int) throws -> CoreOCRTextDraft {
        guard let value = jobs[job], value.pages.indices.contains(ordinal), let text = value.pages[ordinal].text else {
            throw CoreOCRSessionError.invalidInput
        }
        let key = CoreOCRDraftKey(job: job, ordinal: ordinal)
        if let draft = drafts[key] { return draft }
        let draft = CoreOCRTextDraft(text, revision: value.revision); drafts[key] = draft; return draft
    }

    func saveCorrection(job: OCRJobRef, ordinal: Int, text: String? = nil, command: CoreCommandSubmission? = nil) throws {
        try requireIdle(); try qualify(job)
        guard pending[job] == nil, let value = jobs[job] else { throw CoreOCRSessionError.pending }
        let draft = try draft(job: job, ordinal: ordinal)
        guard value.revision == draft.baselineRevision,
              value.pages[ordinal].text?.utf8.elementsEqual(draft.baseline.utf8) == true else { throw CoreOCRSessionError.rejected }
        if text != nil && draft.isDirty { throw CoreOCRSessionError.dirtyDraft }
        let output = text ?? draft.text, key = CoreOCRDraftKey(job: job, ordinal: ordinal)
        let origin = CoreOCROrigin.correction(key, id: draft.id, generation: draft.generation)
        let request = edit(value, .revisePage(ordinal: ordinal, text: output))
        phase = .committing; messageKey = "ocr.committing"
        work = Task { [weak self] in
            guard let self else { return }; defer { self.finishWork() }
            do { _ = try await self.commit(request, job: job, origin: origin, command: command) }
            catch { self.report(error) }
        }
    }

    func discard(job: OCRJobRef, ordinal: Int) throws {
        try requireIdle(); guard pending[job] == nil else { throw CoreOCRSessionError.pending }
        drafts.removeValue(forKey: .init(job: job, ordinal: ordinal)); messageKey = "ocr.ready"
    }

    func recover(_ reference: OCRJobRef, retry: Bool, command: CoreCommandSubmission? = nil) throws {
        try requireIdle(); try qualify(reference)
        guard let saved = pending[reference] else { throw CoreOCRSessionError.invalidInput }
        phase = .committing; messageKey = "ocr.committing"
        work = Task { [weak self] in
            guard let self else { return }; defer { self.finishWork() }
            do {
                let port = self.port, request = saved.request
                if let result = try await Self.io({ try port.resolveOCR(request.reference) }) {
                    try await self.acceptRecovered(result, job: reference)
                } else if retry {
                    let result = try await Self.io { try port.commitOCR(request) }
                    try await self.acceptRecovered(result, job: reference)
                } else { self.messageKey = "ocr.notRecorded"; return }
                if let command { self.commandBuffer.acknowledge(command) }
            } catch { self.report(error) }
        }
    }

    func submitOutput(job: OCRJobRef, target: OCRTargetRequest, command: CoreCommandSubmission? = nil) throws {
        try requireIdle(); try qualify(job)
        guard pending[job] == nil, let value = jobs[job], value.isComplete, let outputs,
              outputs.settled(value.bindings), !drafts.contains(where: { $0.key.job == job && $0.value.isDirty }) else {
            throw CoreOCRSessionError.pending
        }
        try outputs.validateSubmission(target)
        if let command { outputCommands[target.reference] = command }
        let sourceRevision = value.revision
        let binding = edit(value, .bindTarget(target))
        phase = .committing; messageKey = "ocr.output.checking"
        work = Task { [weak self] in
            guard let self else { return }; defer { self.finishWork() }
            do {
                guard try await self.commit(binding, job: job) else { return }
                guard let saved = self.jobs[job]?.bindings.first(where: { $0.request.reference == target.reference }),
                      saved.sourceRevision == sourceRevision, saved.request == target else { throw CoreOCRSessionError.invalidInput }
                self.messageKey = "ocr.output.checking"
                let success = await outputs.recover(saved.request, attempt: .submitted, job: job)
                guard !self.isRetired else { return }
                self.messageKey = outputs.message(for: target.reference)
                if success {
                    self.acknowledgeOutput(target.reference)
                    if let command { self.commandBuffer.acknowledge(command) }
                }
            } catch { self.report(error) }
        }
    }

    func recoverOutput(job: OCRJobRef, request: CommitRequestRef, retry: Bool, command: CoreCommandSubmission? = nil) throws {
        try requireIdle(); try qualify(job)
        guard pending[job] == nil, let target = jobs[job]?.bindings.first(where: { $0.request.reference == request })?.request,
              let outputs else { throw CoreOCRSessionError.pending }
        phase = .committing; messageKey = "ocr.output.checking"
        work = Task { [weak self] in
            guard let self else { return }; defer { self.finishWork() }
            let success = await outputs.recover(target, attempt: retry ? .retry : .resolve, job: job)
            guard !self.isRetired else { return }
            self.messageKey = outputs.message(for: request)
            if success {
                self.acknowledgeOutput(request)
                if let command { self.commandBuffer.acknowledge(command) }
            }
        }
    }

    func prepareToClose() -> Bool {
        guard !isBusy else { messageKey = "ocr.running"; return false }
        guard pending.isEmpty else { messageKey = "ocr.uncertain"; return false }
        guard outputs?.hasUnsavedInput(jobs: jobs) != true else { messageKey = "core.tasks.unsaved"; return false }
        guard !drafts.values.contains(where: \.isDirty) else { messageKey = "core.tasks.unsaved"; return false }
        return true
    }

    private func process(_ reference: OCRJobRef, cancellation: CoreOCRCancellation) async throws {
        while let value = jobs[reference], let ordinal = value.nextOrdinal, !value.isStopped {
            phase = .recognizing; messageKey = "ocr.running"
            let input = value.pages[ordinal].input, config = value.definition.configuration, runner = CoreOCRPageRecognizer(resources: resources)
            let attempt = UUID()
            let result = try await Self.io { try runner.recognize(input, configuration: config, attempt: attempt, cancellation: cancellation) }
            guard let current = jobs[reference], current.revision == value.revision else { throw CoreOCRSessionError.invalidInput }
            guard try await commit(edit(current, .recordPage(ordinal: ordinal, result: result)), job: reference) else { return }
            if !result.isSuccess { messageKey = result.state == .failed(.cancelled) ? "ocr.cancelled" : "ocr.stopped"; return }
        }
        if jobs[reference]?.isComplete == true { messageKey = "ocr.complete"; acknowledgeCompletion(reference) }
    }

    private func commit(_ request: LocalOCRRequest, job: OCRJobRef, origin: CoreOCROrigin = .progress,
                        command: CoreCommandSubmission? = nil) async throws -> Bool {
        guard pending[job] == nil else { throw CoreOCRSessionError.pending }
        pending[job] = .init(request: request, origin: origin, sourcePage: try pendingInput(request, job: job), command: command)
        phase = .committing; messageKey = "ocr.committing"
        let port = self.port
        try accept(try await Self.io { try port.commitOCR(request) }, job: job)
        return pending[job] == nil
    }

    private func accept(_ outcome: CommitOutcome<OCRJobSnapshot>, job: OCRJobRef, authoritative: OCRJobSnapshot? = nil) throws {
        guard let saved = pending[job] else { throw CoreOCRSessionError.invalidInput }
        let snapshot: OCRJobSnapshot
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == saved.request.reference else { throw CoreOCRSessionError.invalidInput }; snapshot = receipt.output
        case .noChange(let receipt):
            guard receipt.request == saved.request.reference else { throw CoreOCRSessionError.invalidInput }; snapshot = receipt.output
        case .indeterminate(let reference):
            guard reference == saved.request.reference else { throw CoreOCRSessionError.invalidInput }; throw CoreOCRSessionError.pending
        case .rejected: pending.removeValue(forKey: job); throw CoreOCRSessionError.rejected
        }
        try qualify(snapshot.definition.reference)
        guard snapshot.definition.reference == job else { throw CoreOCRSessionError.invalidInput }
        let preserving: CoreOCRDraftKey?
        if case .correction(let key, let id, let generation) = saved.origin {
            guard snapshot.pages.indices.contains(key.ordinal) else { throw CoreOCRSessionError.invalidInput }
            if let draft = drafts[key], draft.id == id, let text = snapshot.pages[key.ordinal].text {
                draft.acknowledge(text, generation: generation, revision: snapshot.revision)
            }
            preserving = key
        } else { preserving = nil }
        if let authoritative {
            guard authoritative.definition == snapshot.definition else { throw CoreOCRSessionError.invalidInput }
        }
        acceptRead(authoritative ?? snapshot, preserving: preserving)
        if let command = saved.command { commandBuffer.acknowledge(command) }
        pending.removeValue(forKey: job)
        let shown = selected.flatMap { jobs[$0] }
        if let selected, pending[selected] != nil { messageKey = "ocr.uncertain" }
        else { messageKey = shown?.isComplete == true ? "ocr.complete" : "ocr.ready" }
        if snapshot.isComplete { acknowledgeCompletion(job) }
    }

    private func acceptRecovered(_ outcome: CommitOutcome<OCRJobSnapshot>, job: OCRJobRef) async throws {
        switch outcome {
        case .rejected, .indeterminate: try accept(outcome, job: job)
        case .committed, .alreadyCommitted, .noChange:
            let latest = try await read(job)
            try accept(outcome, job: job, authoritative: latest)
        }
    }

    private func pendingInput(_ request: LocalOCRRequest, job: OCRJobRef) throws -> OCRInputPage {
        switch request.mutation {
        case .create(let definition, _):
            guard let first = definition.pages.first else { throw CoreOCRSessionError.invalidInput }; return first
        case .edit(let change):
            switch change.edit {
            case .recordPage(_, let result): return result.input
            case .revisePage(let ordinal, _):
                guard let value = jobs[job], value.pages.indices.contains(ordinal) else { throw CoreOCRSessionError.invalidInput }
                return value.pages[ordinal].input
            case .resume:
                guard let value = jobs[job], let ordinal = value.nextOrdinal else { throw CoreOCRSessionError.invalidInput }
                return value.pages[ordinal].input
            case .bindTarget:
                guard let first = jobs[job]?.definition.pages.first else { throw CoreOCRSessionError.invalidInput }; return first
            }
        }
    }

    private func acknowledgeOutput(_ request: CommitRequestRef) {
        outputs?.acknowledgeInput(request)
        if let command = outputCommands.removeValue(forKey: request) { commandBuffer.acknowledge(command) }
    }
    private func acknowledgeCompletion(_ reference: OCRJobRef) {
        if let command = completionCommands.removeValue(forKey: reference) { commandBuffer.acknowledge(command) }
    }
    private func acceptRead(_ value: OCRJobSnapshot, preserving: CoreOCRDraftKey? = nil) {
        jobs[value.definition.reference] = value
        for (ordinal, page) in value.pages.enumerated() {
            let key = CoreOCRDraftKey(job: value.definition.reference, ordinal: ordinal)
            if key == preserving { continue }
            if let text = page.text, let draft = drafts[key], !draft.hasUnacknowledgedInput {
                drafts[key] = CoreOCRTextDraft(text, revision: value.revision)
            }
        }
    }
    private func read(_ reference: OCRJobRef) async throws -> OCRJobSnapshot {
        let port = self.port
        guard let value = try await Self.io({ try port.readOCRJob(reference) }) else { throw CoreOCRSessionError.invalidInput }
        try qualify(value.definition.reference)
        guard value.definition.reference == reference else { throw CoreOCRSessionError.invalidInput }; return value
    }
    private func request(_ mutation: LocalOCRMutation) -> LocalOCRRequest {
        .init(reference: .init(library: library, invocation: .fresh(), request: .fresh()), mutation: mutation)
    }
    private func edit(_ value: OCRJobSnapshot, _ edit: OCRJobEdit) -> LocalOCRRequest {
        request(.edit(.init(reference: value.definition.reference, expectedRevision: value.revision, newRevision: .fresh(), edit: edit)))
    }
    private func qualify(_ reference: OCRJobRef) throws {
        guard reference.library == library else { throw CoreOCRSessionError.invalidInput }
    }
    private func requireIdle() throws {
        guard !isRetired, !isBusy else { throw CoreOCRSessionError.busy }
    }
    private func finishWork() { work = nil; cancellation = nil; workingJob = nil; phase = .idle }
    private func report(_ error: any Error) {
        if !pending.isEmpty { messageKey = "ocr.uncertain"; return }
        switch error {
        case CoreOCRSessionError.pending: messageKey = "ocr.uncertain"
        case CoreOCRSessionError.rejected: messageKey = "core.tasks.conflict"
        case is CancellationError: messageKey = "ocr.cancelled"
        default: messageKey = "ocr.failed"
        }
    }
    nonisolated private static func io<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated, operation: body).value
    }
    nonisolated private static func inputs(_ sources: [(ContentVersionRef, ResourceLifecycleWitness)], selection: CoreOCRPageSelection,
                                          resources: any ResourcePersistencePort, cancellation: CoreOCRCancellation) throws -> [OCRInputPage] {
        var inputs: [OCRInputPage] = []
        for (source, witness) in sources {
            try cancellation.check()
            try resources.requireActiveLifecycle(witness)
            let read = try resources.openResourceVersion(source)
            try resources.requireActiveLifecycle(witness)
            guard read.content.reference == source else { throw CoreOCRSessionError.invalidInput }
            let pages: [Int]
            switch selection {
            case .all:
                let count = try CoreOCRRasterizer().pageCount(content: read.content, source: read.source, cancellation: cancellation)
                guard count <= 1000, inputs.count <= 1000 - count else { throw CoreOCRSessionError.invalidInput }
                pages = Array(1...count)
            case .explicit(let values): pages = values
            }
            guard !pages.isEmpty, pages.count <= 1000, inputs.count <= 1000 - pages.count else { throw CoreOCRSessionError.invalidInput }
            try resources.requireActiveLifecycle(witness)
            inputs += try pages.map { try OCRInputPage(source: source, page: $0, sourceLifecycleRevision: witness.revision) }
        }
        return inputs
    }
}
