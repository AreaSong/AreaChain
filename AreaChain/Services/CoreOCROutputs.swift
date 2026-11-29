import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

enum CoreOCROutputState: Equatable {
    case checking, notRecorded, uncertain, rejected, completed(ObjectRef)
    var key: String {
        switch self {
        case .checking: "ocr.output.checking"
        case .notRecorded: "ocr.output.notRecorded"
        case .uncertain: "ocr.output.uncertain"
        case .rejected: "core.tasks.conflict"
        case .completed: "ocr.output.saved"
        }
    }
    var isSettled: Bool {
        switch self {
        case .completed, .rejected: true
        default: false
        }
    }
}

/// 只提交作业中已持久绑定的完整请求；核对/重试从不重新生成正文、目标ID或CAS。
@MainActor @Observable final class CoreOCROutputs {
    private var tasks: any TaskAggregatePersistencePort
    private var records: any RecordPersistencePort
    private(set) var states: [CommitRequestRef: CoreOCROutputState] = [:]
    private var inputDrafts: [OCRJobRef: CoreOCROutputDraft] = [:]
    private var submittedInputs: [CommitRequestRef: CoreOCROutputInputSubmission] = [:]
    private(set) var refreshFailures: Set<CommitRequestRef> = []
    @ObservationIgnored var onTaskSaved: ((TaskAggregateSnapshot) throws -> Void)?
    @ObservationIgnored var onRecordSaved: ((RecordAggregateSnapshot) throws -> Void)?
    init(tasks: any TaskAggregatePersistencePort, records: any RecordPersistencePort) { self.tasks = tasks; self.records = records }
    func replace(tasks: any TaskAggregatePersistencePort, records: any RecordPersistencePort) { self.tasks = tasks; self.records = records }
    func settled(_ bindings: [OCRTargetBinding]) -> Bool { bindings.allSatisfy { states[$0.request.reference]?.isSettled == true } }

    func draft(job: OCRJobRef) -> CoreOCROutputDraft {
        if let draft = inputDrafts[job] { return draft }
        let draft = CoreOCROutputDraft(); inputDrafts[job] = draft; return draft
    }
    func rememberInput(job: OCRJobRef, request: CommitRequestRef) {
        let draft = draft(job: job)
        submittedInputs[request] = .init(job: job, id: draft.id, generation: draft.generation)
    }
    func acknowledgeInput(_ request: CommitRequestRef) {
        guard let saved = submittedInputs.removeValue(forKey: request), let draft = inputDrafts[saved.job],
              draft.id == saved.id, draft.generation == saved.generation else { return }
        draft.title = ""
    }
    func hasUnsavedInput(jobs: [OCRJobRef: OCRJobSnapshot]) -> Bool {
        inputDrafts.contains { job, draft in
            guard !draft.title.isEmpty else { return false }
            return !submittedInputs.contains { request, submitted in
                submitted.job == job && submitted.id == draft.id && submitted.generation == draft.generation &&
                    jobs[job]?.bindings.contains(where: { $0.request.reference == request }) == true
            }
        }
    }
    func message(for request: CommitRequestRef) -> String {
        refreshFailures.contains(request) ? "core.tasks.savedRefreshFailed" : states[request]?.key ?? "ocr.output.unverified"
    }

    @discardableResult func recover(_ target: OCRTargetRequest, retry: Bool) async -> Bool {
        let reference = target.reference
        states[reference] = .checking
        do {
            switch target {
            case .task(let request):
                guard request.mutation.acceptsOCRTargetBinding else { throw CoreOCRSessionError.invalidInput }
                let port = tasks
                let found = try await Self.io { try port.resolve(request.reference) }
                let result: CommitOutcome<TaskAggregateSnapshot>?
                if let found { result = found }
                else if retry { result = try await Self.io { try port.commit(request) } }
                else { result = nil }
                guard let result else { states[reference] = .notRecorded; return false }
                guard let output = try accepted(result, request: reference) else { return false }
                guard output.occurrence.reference == target.coreTaskReference else { throw CoreOCRSessionError.invalidInput }
                states[reference] = .completed(output.definition.reference.object)
                do {
                    guard let latest = try await Self.io({ try port.readTask(output.occurrence.reference) }),
                          latest.occurrence.reference == output.occurrence.reference else { throw CoreOCRSessionError.invalidInput }
                    try onTaskSaved?(latest); refreshFailures.remove(reference)
                } catch { refreshFailures.insert(reference) }

            case .record(let request):
                guard request.mutation.acceptsOCRTargetBinding else { throw CoreOCRSessionError.invalidInput }
                let port = records
                let found = try await Self.io { try port.resolveRecord(request.reference) }
                let result: CommitOutcome<RecordAggregateSnapshot>?
                if let found { result = found }
                else if retry { result = try await Self.io { try port.commitRecord(request) } }
                else { result = nil }
                guard let result else { states[reference] = .notRecorded; return false }
                guard let output = try accepted(result, request: reference) else { return false }
                guard output.metadata.reference.object == target.coreTargetObject else { throw CoreOCRSessionError.invalidInput }
                states[reference] = .completed(output.metadata.reference.object)
                do {
                    guard let latest = try await Self.io({ try port.readRecord(output.metadata.reference.object) }),
                          latest.metadata.reference.object == output.metadata.reference.object else { throw CoreOCRSessionError.invalidInput }
                    try onRecordSaved?(latest); refreshFailures.remove(reference)
                } catch { refreshFailures.insert(reference) }

            }
            return true
        } catch { states[reference] = .uncertain; return false }
    }

    private func accepted<Value: Equatable & Sendable>(_ result: CommitOutcome<Value>, request: CommitRequestRef) throws -> Value? {
        switch result {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == request else { throw CoreOCRSessionError.invalidInput }; return receipt.output
        case .noChange(let receipt):
            guard receipt.request == request else { throw CoreOCRSessionError.invalidInput }; return receipt.output
        case .rejected: states[request] = .rejected; return nil
        case .indeterminate(let reference):
            guard reference == request else { throw CoreOCRSessionError.invalidInput }; throw CoreOCRSessionError.pending
        }
    }
    nonisolated private static func io<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated, operation: body).value
    }
}

extension OCRTargetRequest {
    var coreTaskReference: OccurrenceRef? {
        guard case .task(let request) = self else { return nil }
        return request.mutation.target
    }
    var coreTargetObject: ObjectRef {
        switch self {
        case .task: return coreTaskReference!.task
        case .record(let request):
            switch request.mutation {
            case .create(let value): return value.metadata.reference.object
            case .edit(let value): return value.metadata.reference.object
            case .contentHistory(let value): return value.metadata.reference.object
            }
        }
    }
}
