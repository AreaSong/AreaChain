import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

enum CoreClipboardFilePublicationStage: Equatable {
    case beforeMember(UUID)
    case afterCollection(FileImportBatchRef)
}

/// 批次只保存来源和原child请求；成功成果来自原Resource回执，失败不会回滚已发布成员。
@MainActor @Observable final class CoreClipboardFilesSession {
    private struct CollectionDraft {
        var input: CoreFileImportCollectionInput
        let generation = UUID()
    }
    private var port: any FileImportBatchPort
    private let reader: CoreClipboardFilesReader?
    private let observePublication: ((CoreClipboardFilePublicationStage) throws -> Void)?
    let library: LibraryID
    private let buffer: CoreCommandBuffer
    private(set) var isRetired = false
    var hasSource: Bool { reader != nil }
    private(set) var observations: [CoreFileImportObservation] = []
    private(set) var rows: [FileImportBatchSnapshot] = []
    private(set) var pending: [FileImportBatchRef: FileImportBatchInput] = [:]
    private var durable: Set<FileImportBatchRef> = []
    private var commands: [FileImportBatchRef: CoreCommandSubmission] = [:]
    private(set) var verified: Set<CommitRequestRef> = []
    private var confirmed: [FileImportBatchRef: FileImportBatchInput] = [:]
    private var confirmedCollections: [FileImportBatchRef: CollectionStoredResult] = [:]
    private var confirmedCurrents: [FileImportBatchRef: ManualCollectionSnapshot] = [:]
    private var collectionTombstones: [FileImportBatchRef: ManualCollectionSnapshot] = [:]
    private var retiredCollections: Set<ObjectRevisionRef> = []
    private var collectionDrafts: [UUID: CollectionDraft] = [:]
    private var submittedCollectionDrafts: [FileImportBatchRef: UUID] = [:]
    private(set) var next: UUID?
    private(set) var work: Task<Void, Never>?
    private(set) var observing = false
    var canCancelObservation: Bool { !isRetired && observing && work != nil }
    private(set) var messageKey = "clipboard.files.ready"
    var onFeedback: ((String) -> Void)?
    var onPublished: ((ResourceSnapshot) -> Void)?
    var canClose: Bool { work == nil && pending.keys.allSatisfy { durable.contains($0) } }
    init(port: any FileImportBatchPort, library: LibraryID, commandBuffer: CoreCommandBuffer, reader: CoreClipboardFilesReader?,
         observePublication: ((CoreClipboardFilePublicationStage) throws -> Void)? = nil) {
        self.port = port; self.library = library; buffer = commandBuffer; self.reader = reader
        self.observePublication = observePublication
    }
    func retire() {
        isRetired = true
        reader?.retire()
        onFeedback = nil; onPublished = nil
    }
    func replacePort(_ port: any FileImportBatchPort) throws {
        try requireActive()
        guard canClose else { throw CoreClipboardFailure.busy }; self.port = port; verified = []
    }
    func observe(sample: Bool, command: CoreCommandSubmission? = nil) throws {
        try requireActive()
        guard let reader else { throw CoreClipboardFailure.unavailable }
        guard work == nil else { throw CoreClipboardFailure.busy }
        observing = true
        start(command: command) {
            let value = try await (sample ? reader.sample() : reader.observe())
            try Task.checkCancellation()
            try self.requireActive()
            guard value.input.reference.library == self.library else { throw CoreClipboardFailure.invalidTarget }
            self.observations.insert(value, at: 0); self.feedback("clipboard.files.observed"); return true
        }
    }
    func cancelObservation(command: CoreCommandSubmission? = nil) throws {
        guard canCancelObservation else { throw CoreClipboardFailure.invalidTarget }
        work?.cancel(); feedback("clipboard.files.cancelled")
        if let command { buffer.acknowledge(command) }
    }
    func clearHistory() throws {
        try requireActive()
        guard canClose else { throw CoreClipboardFailure.busy }
        observations = []; collectionDrafts = [:]; submittedCollectionDrafts = [:]
    }

    func collectionDraft(_ observation: UUID) -> CoreFileImportCollectionInput {
        collectionDrafts[observation]?.input ?? .init(title: "", mode: .current)
    }

    func editCollectionDraft(_ observation: UUID, title: String? = nil, mode: FileImportCollectionMode? = nil) {
        guard !isRetired, observations.contains(where: { $0.input.observation == observation }) else { return }
        let previous = collectionDraft(observation)
        let next = CoreFileImportCollectionInput(title: title ?? previous.title, mode: mode ?? previous.mode)
        if next != previous { collectionDrafts[observation] = .init(input: next) }
    }

    @discardableResult func retain(_ observation: UUID, collection: CoreFileImportCollectionInput? = nil,
                                   command: CoreCommandSubmission? = nil) throws -> FileImportBatchRef {
        try requireActive()
        guard hasSource else { throw CoreClipboardFailure.unavailable }
        guard work == nil else { throw CoreClipboardFailure.busy }
        if let collection, let reference = continuingCollection(observation, input: collection, command: command) {
            try recover(reference, retry: true, command: command)
            return reference
        }
        guard let value = observations.first(where: { $0.input.observation == observation }) else { throw CoreClipboardFailure.invalidTarget }
        let input = try value.executionInput(collection: collection); pending[input.reference] = input; commands[input.reference] = command
        if command == nil, let collection, let draft = collectionDrafts[observation], draft.input == collection {
            submittedCollectionDrafts[input.reference] = draft.generation
        }
        start(command: nil) { try await self.prepare(input) }; return input.reference
    }

    private func continuingCollection(_ observation: UUID, input: CoreFileImportCollectionInput,
                                      command: CoreCommandSubmission?) -> FileImportBatchRef? {
        if let command {
            return commands.first {
                $0.value == command && pending[$0.key]?.observation == observation && pending[$0.key]?.collectionRequest != nil
            }?.key
        }
        guard let draft = collectionDrafts[observation], draft.input == input else { return nil }
        return submittedCollectionDrafts.first {
            $0.value == draft.generation && pending[$0.key]?.observation == observation
        }?.key
    }
    func reload(more: Bool = false, command: CoreCommandSubmission? = nil) throws {
        try requireActive()
        guard work == nil, !more || next != nil else { throw CoreClipboardFailure.busy }
        let cursor = more ? next : nil, port = port
        start(command: command) {
            let page = try await Self.io { try port.listFileImportBatches(limit: 50, after: cursor) }
            guard page.items.count <= 50, Set(page.items.map(\.input.reference)).count == page.items.count else {
                throw CoreClipboardFailure.invalidTarget
            }
            if let next = page.next {
                guard page.items.count == 50, next == page.items.last?.input.reference.batch, next != cursor else { throw CoreClipboardFailure.invalidTarget }
            }
            var previous = cursor?.uuidString ?? ""
            var restorationChecks: [CollectionRestorationCheck] = []
            for row in page.items {
                let key = row.input.reference.batch.uuidString
                guard key > previous else { throw CoreClipboardFailure.invalidTarget }; previous = key
                if let check = try self.checkForBatch(row, reference: row.input.reference) { restorationChecks.append(check) }
            }
            if more, page.items.contains(where: { incoming in self.rows.contains { $0.input.reference == incoming.input.reference } }) {
                throw CoreClipboardFailure.invalidTarget
            }
            try await self.confirmRestorations(restorationChecks)
            self.verified.subtract(page.items.flatMap { $0.input.members.map(\.request.reference) })
            for row in page.items { self.rememberCollection(row) }
            self.rows = more ? self.rows + page.items : page.items; self.next = page.next
            self.feedback("clipboard.files.listed"); return true
        }
    }
    func recover(_ ref: FileImportBatchRef, retry: Bool, command: CoreCommandSubmission? = nil) throws {
        try requireActive()
        guard work == nil, ref.library == library else { throw CoreClipboardFailure.busy }
        start(command: command) {
            let port = self.port
            if let row = try await Self.io({ try port.readFileImportBatch(ref) }) {
                try await self.validate(row, reference: ref); self.durable.insert(ref); self.upsert(row)
                return try await self.advance(ref, retry: retry)
            }
            if retry, let input = self.pending[ref] { return try await self.prepare(input) }
            self.feedback("clipboard.files.uncertain"); return false
        }
    }
    func published(_ ref: FileImportBatchRef, member: UUID) throws -> ContentVersionRef {
        try requireActive()
        guard let row = rows.first(where: { $0.input.reference == ref }), let item = row.items.first(where: { $0.member.id == member }),
              confirmed[ref] == row.input, verified.contains(item.member.request.reference), let result = item.outcome else {
            throw CoreClipboardFailure.invalidTarget
        }
        try validateOutcome(result, member: item.member)
        guard Self.saved(result) else { throw CoreClipboardFailure.invalidTarget }; return item.member.resource.content.reference
    }
    func collectionToOpen(_ ref: FileImportBatchRef) throws -> ObjectRef {
        try requireActive()
        guard let row = rows.first(where: { $0.input.reference == ref }),
              let collection = row.collection, confirmedCollections[ref] == collection.result, !collection.current.isDeleted else {
            throw CoreClipboardFailure.invalidTarget
        }
        return collection.current.reference.object
    }
    private func prepare(_ input: FileImportBatchInput) async throws -> Bool {
        let port = port
        switch try await Self.io({ try port.prepareFileImportBatch(input) }) {
        case .prepared(let row):
            try await validate(row, reference: input.reference); durable.insert(input.reference); upsert(row)
            return try await advance(input.reference, retry: true)
        case .indeterminate(let ref):
            guard ref == input.reference else { throw CoreClipboardFailure.invalidTarget }; feedback("clipboard.files.uncertain"); return false
        case .rejected:
            pending.removeValue(forKey: input.reference); commands.removeValue(forKey: input.reference)
            submittedCollectionDrafts.removeValue(forKey: input.reference)
            feedback("clipboard.files.stopped"); return false
        }
    }
    private func advance(_ ref: FileImportBatchRef, retry: Bool) async throws -> Bool {
        guard let row = rows.first(where: { $0.input.reference == ref }) else { throw CoreClipboardFailure.invalidTarget }
        let port = port
        for member in row.input.members {
            if let result = try await Self.io({ try port.resolveFileImportMember(ref, member: member.id) }) {
                guard try consume(result, member: member, batch: ref) else { return false }; continue
            }
            guard !knownPublished(ref, member: member.id) else { throw CoreClipboardFailure.invalidTarget }
            guard retry else {
                feedback("clipboard.files.prepared")
                return row.input.collectionRequest == nil
            }
            var preparation = try await Self.io { try port.prepareFileImportMember(ref, member: member.id, source: nil) }
            if case .needsSource = preparation {
                preparation = try await prepareFromSource(ref, member: member, port: port)
            }
            switch preparation {
            case .ready(let request):
                guard request == member.request else { throw CoreClipboardFailure.invalidTarget }
                try observePublication?(.beforeMember(member.id))
                guard try consume(await Self.io { try port.publishFileImportMember(ref, member: member.id) }, member: member, batch: ref) else { return false }
            case .published(let result): guard try consume(result, member: member, batch: ref) else { return false }
            case .indeterminate(let returned):
                guard returned == member.request.reference else { throw CoreClipboardFailure.invalidTarget }
                feedback("clipboard.files.uncertain"); return false
            case .needsSource, .rejected: feedback("clipboard.files.stopped"); return false
            }
        }
        if let request = row.input.collectionRequest {
            guard try await confirmCollection(ref, request: request, retry: retry) else { return false }
        }
        pending.removeValue(forKey: ref)
        if let generation = submittedCollectionDrafts.removeValue(forKey: ref),
           collectionDrafts[row.input.observation]?.generation == generation {
            collectionDrafts.removeValue(forKey: row.input.observation)
        }
        if let command = commands.removeValue(forKey: ref) { buffer.acknowledge(command) }
        feedback(row.input.collectionRequest == nil ? "clipboard.files.saved" : "clipboard.files.collectionSaved"); return true
    }

    private func prepareFromSource(_ ref: FileImportBatchRef, member: FileImportMember,
                                   port: any FileImportBatchPort) async throws -> FileImportMemberPreparation {
        guard let reader else { return .needsSource }
        do {
            let source = try await Self.io { try reader.source(for: member) }
            defer { source.close() }
            return try await Self.io { try port.prepareFileImportMember(ref, member: member.id, source: source) }
        } catch is CoreResourceSourceError { return .needsSource }
    }

    private func confirmCollection(_ ref: FileImportBatchRef, request: LocalCollectionRequest, retry: Bool) async throws -> Bool {
        let port = port
        if try await readLatest(ref, from: port).collection != nil { return true }
        guard retry else { feedback("clipboard.files.collectionPending"); return false }
        switch try await Self.io({ try port.publishFileImportCollection(ref) }) {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == request.reference else { throw CoreClipboardFailure.invalidTarget }
            try observePublication?(.afterCollection(ref))
            let result = try CollectionStoredResult(request: request, baseline: nil, output: receipt.output, commitID: receipt.commit)
            guard try await readLatest(ref, from: port).collection?.result == result else { throw CoreClipboardFailure.invalidTarget }
            return true
        case .indeterminate(let returned):
            guard returned == request.reference else { throw CoreClipboardFailure.invalidTarget }
            feedback("clipboard.files.uncertain"); return false
        case .rejected: feedback("clipboard.files.stopped"); return false
        case .noChange: throw CoreClipboardFailure.invalidTarget
        }
    }

    private func readLatest(_ ref: FileImportBatchRef, from port: any FileImportBatchPort) async throws -> FileImportBatchSnapshot {
        guard let row = try await Self.io({ try port.readFileImportBatch(ref) }) else { throw CoreClipboardFailure.invalidTarget }
        try await validate(row, reference: ref); upsert(row); return row
    }
    private func consume(_ result: CommitOutcome<ResourceSnapshot>, member: FileImportMember, batch: FileImportBatchRef) throws -> Bool {
        try validateOutcome(result, member: member)
        guard Self.saved(result) else {
            feedback(Self.unknown(result) ? "clipboard.files.uncertain" : "clipboard.files.stopped"); return false
        }
        guard let index = rows.firstIndex(where: { $0.input.reference == batch }) else { throw CoreClipboardFailure.invalidTarget }
        let row = rows[index]
        rows[index] = try .init(input: row.input, items: row.items.map {
            .init(member: $0.member, outcome: $0.member.id == member.id ? result : $0.outcome)
        }, collection: row.collection)
        confirmed[batch] = row.input; verified.insert(member.request.reference); onPublished?(member.resource); return true
    }
    private func validate(_ row: FileImportBatchSnapshot, reference: FileImportBatchRef) async throws {
        if let check = try checkForBatch(row, reference: reference) { try await confirmRestorations([check]) }
    }
    private func checkForBatch(_ row: FileImportBatchSnapshot, reference: FileImportBatchRef) throws -> CollectionRestorationCheck? {
        guard reference.library == library, row.input.reference == reference, row.items.map(\.member) == row.input.members else {
            throw CoreClipboardFailure.invalidTarget
        }
        if let old = confirmed[reference], old != row.input { throw CoreClipboardFailure.invalidTarget }
        if let old = pending[reference], old != row.input { throw CoreClipboardFailure.invalidTarget }
        if let old = rows.first(where: { $0.input.reference == reference }), old.input != row.input { throw CoreClipboardFailure.invalidTarget }
        if let old = confirmedCollections[reference], old != row.collection?.result { throw CoreClipboardFailure.invalidTarget }
        var restorationCheck: CollectionRestorationCheck?
        if let prior = confirmedCurrents[reference] {
            guard let current = row.collection?.current, current.modifiedAt.value >= prior.modifiedAt.value,
                  !retiredCollections.contains(current.reference),
                  current.reference != prior.reference || current == prior else { throw CoreClipboardFailure.invalidTarget }
            if let tombstone = collectionTombstones[reference], !current.isDeleted {
                restorationCheck = .init(from: tombstone, to: current)
            }
        }
        var unfinished = false
        for item in row.items {
            if let result = item.outcome {
                try validateOutcome(result, member: item.member)
                guard !unfinished, Self.saved(result) else { throw CoreClipboardFailure.invalidTarget }
            } else { unfinished = true }
            if knownPublished(reference, member: item.member.id), item.outcome == nil { throw CoreClipboardFailure.invalidTarget }
        }
        return restorationCheck
    }
    private func confirmRestorations(_ checks: [CollectionRestorationCheck]) async throws {
        guard !checks.isEmpty else { return }
        let port = port
        guard try await Self.io({ try port.confirmsCollectionRestorations(checks) }) else {
            throw CoreClipboardFailure.invalidTarget
        }
    }
    private func validateOutcome(_ result: CommitOutcome<ResourceSnapshot>, member: FileImportMember) throws {
        switch result {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == member.request.reference, receipt.output == member.resource else { throw CoreClipboardFailure.invalidTarget }
        case .noChange: throw CoreClipboardFailure.invalidTarget
        case .indeterminate(let ref): guard ref == member.request.reference else { throw CoreClipboardFailure.invalidTarget }
        case .rejected: break
        }
    }
    private func knownPublished(_ ref: FileImportBatchRef, member: UUID) -> Bool {
        rows.first(where: { $0.input.reference == ref })?.items.first(where: { $0.member.id == member })?.outcome.map(Self.saved) == true
    }
    private static func saved(_ result: CommitOutcome<ResourceSnapshot>) -> Bool {
        switch result {
        case .committed, .alreadyCommitted: true
        default: false
        }
    }
    private static func unknown(_ result: CommitOutcome<ResourceSnapshot>) -> Bool {
        if case .indeterminate = result { return true }; return false
    }
    private func upsert(_ row: FileImportBatchSnapshot) {
        rememberCollection(row)
        if let index = rows.firstIndex(where: { $0.input.reference == row.input.reference }) { rows[index] = row } else { rows.insert(row, at: 0) }
    }
    private func rememberCollection(_ row: FileImportBatchSnapshot) {
        if let collection = row.collection {
            let ref = row.input.reference
            if let prior = confirmedCurrents[ref], prior.reference != collection.current.reference {
                retiredCollections.insert(prior.reference)
            }
            if collection.result.output.reference != collection.current.reference {
                retiredCollections.insert(collection.result.output.reference)
            }
            if collection.current.isDeleted { collectionTombstones[ref] = collection.current }
            confirmed[ref] = row.input; confirmedCollections[ref] = collection.result; confirmedCurrents[ref] = collection.current
        }
    }
    private func start(command: CoreCommandSubmission?, body: @escaping @MainActor () async throws -> Bool) {
        work = Task {
            defer { self.work = nil; self.observing = false }
            do {
                try self.requireActive()
                if try await body(), !self.isRetired, let command { self.buffer.acknowledge(command) }
            }
            catch is CancellationError { self.feedback("clipboard.files.cancelled") }
            catch { self.feedback("clipboard.files.uncertain") }
        }
        feedback("clipboard.files.processing")
    }
    private func requireActive() throws {
        guard !isRetired else { throw CoreClipboardFailure.unavailable }
    }
    private func feedback(_ key: String) { messageKey = key; onFeedback?(key) }
    private nonisolated static func io<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try body() }.value
    }
}
