import ApplicationCore
import CoreContracts
import Foundation
import Observation

struct CorePipelineControlTicket: Equatable {
    let mount: UUID
    let version: PipelineRunVersion
}

/// 仅适配持久端口和会话投影。所有动作仍由同一个 CoreCommandPipeline 顺序执行。
@MainActor @Observable
final class CorePipelineJournal {
    let mount = UUID()
    let library: LibraryID
    private let port: any PipelineRunPersistencePort
    private(set) var runs: [PipelineRunSummary] = []
    private(set) var selected: PipelineRunSnapshot?
    private(set) var unresolved: InvocationID?
    private(set) var pendingBegin: PipelineRunIntent?
    private(set) var discoveryFailed = false
    private(set) var hasEarlierRuns = false
    private(set) var isPresented = false
    private(set) var presentationGeneration = UUID()

    init(port: any PipelineRunPersistencePort, library: LibraryID) {
        self.port = port; self.library = library
        do { try acceptList(port.listPipelineRuns(limit: 100, before: nil)) }
        catch { discoveryFailed = true }
    }

    func ticket(_ run: PipelineRunSummary) -> CorePipelineControlTicket { .init(mount: mount, version: run.version) }

    func present(ifCurrent generation: UUID) {
        if generation == presentationGeneration { isPresented = true }
    }

    func closePresentation() {
        presentationGeneration = UUID()
        isPresented = false
    }
    func currentTicket(_ id: InvocationID) -> CorePipelineControlTicket? {
        if unresolved == id, selected?.intent.id != id { return .init(mount: mount, version: .init(id: id, revision: 0)) }
        guard let selected, selected.intent.id == id else { return nil }
        return ticket(selected.summary)
    }

    func lists(before: Int64? = nil) async throws {
        let port = port
        try acceptList(await Self.io { try port.listPipelineRuns(limit: 100, before: before) })
    }

    private func acceptList(_ values: [PipelineRunSummary]) throws {
        guard values.count <= 100, values.allSatisfy({ $0.library == library }),
              zip(values, values.dropFirst()).allSatisfy({ $0.ordinal > $1.ordinal }),
              Set(values.map(\.id)).count == values.count else { throw PipelineRunFailure.invalidReply }
        runs = values; discoveryFailed = false; hasEarlierRuns = values.count == 100
    }

    func begin(_ intent: PipelineRunIntent) async throws -> PipelineRunSnapshot {
        pendingBegin = intent; selected = nil; unresolved = intent.id
        let port = port
        let outcome = try await mutation(id: intent.id) { try port.beginPipelineRun(intent) }
        let saved = try confirm(outcome, id: intent.id, intent: intent) {
            $0.version.revision == 1 && $0.phase == .waiting && $0.search == nil && $0.tasks == nil && $0.prepared == nil && $0.result == nil
        }
        pendingBegin = nil
        return saved
    }

    func query(_ id: InvocationID, expected: PipelineRunVersion? = nil) async throws -> PipelineRunSnapshot? {
        let port = port
        let saved = try await Self.io { try port.readPipelineRun(id) }
        if let saved {
            let original = pendingBegin?.id == id ? pendingBegin : selected?.intent.id == id ? selected?.intent : nil
            try verify(saved, for: id, intent: original)
            guard expected.map({ $0 == saved.version }) ?? true else { throw PipelineRunError.staleVersion }
            adopt(saved)
            if pendingBegin?.id == id { pendingBegin = nil }
        } else if selected?.intent.id == id { throw PipelineRunFailure.invalidReply }
        if unresolved == id { unresolved = nil }
        return saved
    }

    func update(_ update: PipelineRunUpdate, from run: PipelineRunSnapshot) async throws -> PipelineRunSnapshot {
        let port = port
        let result = try await mutation(id: run.intent.id) { try port.updatePipelineRun(run.version, update) }
        return try confirm(result, id: run.intent.id, intent: run.intent) { self.matches($0, after: update, from: run) }
    }

    func readSearch(_ version: PipelineRunVersion) async throws -> ContentSearchSnapshot {
        let port = port, cancellation = ContentSearchCancellation()
        let read = Task.detached { try port.readPipelineSearch(version, cancellation: cancellation) }
        do {
            return try await withTaskCancellationHandler { try await read.value } onCancel: { cancellation.cancel(); read.cancel() }
        } catch ContentSearchError.cancelled { throw CancellationError() }
    }

    private func mutation(id: InvocationID, _ operation: @escaping @Sendable () throws -> PipelineRunWrite) async throws -> PipelineRunWrite {
        unresolved = id
        do { return try await Self.io(operation) }
        catch let error as PipelineRunError { unresolved = nil; throw error }
    }

    private func confirm(_ outcome: PipelineRunWrite, id: InvocationID, intent: PipelineRunIntent,
                         matches: (PipelineRunSnapshot) -> Bool) throws -> PipelineRunSnapshot {
        guard case .confirmed(let saved) = outcome else { unresolved = id; throw PipelineRunFailure.storageUnknown }
        do {
            try verify(saved, for: id, intent: intent)
            guard matches(saved) else { throw PipelineRunFailure.invalidReply }
        }
        catch { unresolved = id; throw error }
        adopt(saved); unresolved = nil
        return saved
    }

    private func verify(_ saved: PipelineRunSnapshot, for id: InvocationID, intent: PipelineRunIntent?) throws {
        guard saved.intent.id == id, saved.version.id == id, saved.intent.query.query.library == library,
              intent.map({ $0 == saved.intent }) ?? true, saved.version.revision > 0,
              validResult(saved) else { throw PipelineRunFailure.invalidReply }
        if let selected, selected.intent.id == id {
            guard saved.version.revision > selected.version.revision || saved == selected,
                  selected.search.map({ $0 == saved.search }) ?? true, selected.tasks.map({ $0 == saved.tasks }) ?? true,
                  selected.prepared.map({ $0 == saved.prepared }) ?? true, selected.result.map({ $0 == saved.result }) ?? true else {
                throw PipelineRunFailure.invalidReply
            }
        }
    }

    private func validResult(_ run: PipelineRunSnapshot) -> Bool {
        switch run.result {
        case .none: return run.phase != .completed && run.phase != .rejected
        case .rejected(let reason):
            return run.phase == .rejected && (run.prepared != nil ||
                (run.intent.query.query.hasFilters && run.tasks?.count == 1 && reason == .expectedStateMismatch))
        case .indeterminate: return false
        case .committed(let receipt), .alreadyCommitted(let receipt):
            return run.phase == .completed && matchesOutput(receipt.output, reference: receipt.request, run: run, changed: true)
        case .noChange(let receipt):
            return run.phase == .completed && matchesOutput(receipt.output, reference: receipt.request, run: run, changed: false)
        }
    }

    private func matchesOutput(_ output: TaskAggregateSnapshot, reference: CommitRequestRef, run: PipelineRunSnapshot, changed: Bool) -> Bool {
        guard let prepared = run.prepared, prepared.reference == reference, case .state(let edit) = prepared.mutation,
              let target = edit.completionTarget, output.occurrence.reference == edit.reference, output.occurrence.state == .completed,
              output.definition.reference.revision == target.definition, output.document.revision == target.document,
              output.occurrence.revision == (changed ? edit.context.newRevision : edit.context.expectedRevision) else { return false }
        if changed {
            guard let fact = output.occurrence.facts.last, fact.command == .complete, fact.time == edit.fact, fact.restoration == nil else {
                return false
            }
        }
        return true
    }

    private func matches(_ saved: PipelineRunSnapshot, after update: PipelineRunUpdate, from run: PipelineRunSnapshot) -> Bool {
        guard saved.ordinal == run.ordinal, run.version.revision < Int64.max,
              saved.version.revision == run.version.revision + 1 else { return false }
        let search = saved.search == run.search, tasks = saved.tasks == run.tasks
        let prepared = saved.prepared == run.prepared, result = saved.result == run.result
        switch update {
        case .search(let value): return saved.phase == run.phase && saved.search == value && tasks && prepared && result
        case .tasks(let value): return saved.phase == run.phase && search && saved.tasks == value && prepared && result
        case .prepare:
            if saved.phase == .rejected, run.intent.query.query.hasFilters {
                return search && tasks && prepared && saved.result == .rejected(.expectedStateMismatch)
            }
            guard let request = saved.prepared, let hit = run.tasks?.first, let document = hit.documentVersion,
                  request.reference.library == library, request.reference.invocation == run.intent.id,
                  case .state(let edit) = request.mutation, edit.command == .complete, edit.reference.task == hit.object.object,
                  edit.completionTarget == .init(definition: hit.object.revision, document: document.contentRevision),
                  edit.fact.source == .user, edit.fact.occurredAt == .known(edit.fact.recordedAt) else { return false }
            return saved.phase == run.phase && search && tasks && result
        case .commit:
            return search && tasks && prepared && saved.result != nil
        case .pause: return saved.phase == .paused && search && tasks && prepared && result
        case .resume: return saved.phase == .waiting && search && tasks && prepared && result
        case .cancel: return saved.phase == .cancelled && search && tasks && prepared && result
        }
    }

    private func adopt(_ saved: PipelineRunSnapshot) {
        selected = saved
        runs.removeAll { $0.id == saved.intent.id }
        runs.append(saved.summary); runs.sort { $0.ordinal > $1.ordinal }
        if runs.count > 100 { runs.removeLast() }
    }

    private nonisolated static func io<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(operation: operation).value
    }
}

enum PipelineRunFailure: Error { case storageUnknown, invalidReply }
