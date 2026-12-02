import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor @Observable
final class CoreTaskGroupSession {
    struct Intent {
        let request: TaskGroupRequest
        let selection: TaskListFilterSelection?
        let submission: CoreCommandSubmission?
    }

    private(set) var work: Task<Void, Never>?
    private(set) var pending: Intent?
    private var readCancellation: ContentSearchCancellation?
    @ObservationIgnored var clock: () throws -> Instant = { try Instant(Date()) }
    var isBusy: Bool { work != nil || pending != nil }
    var recoveryIsBlocked: Bool { pending != nil && work != nil }

    func cancelPreparation() {
        guard pending == nil else { return }
        readCancellation?.cancel(); work?.cancel()
    }

    func start(_ input: CoreTaskActionInput, in session: CoreTaskSession) throws {
        if input.recurrenceTarget != nil { throw TaskGroupFailure.unsupportedRoot }
        guard !isBusy, !session.hasPendingWrite, session.documentEditingAvailable,
              session.calendar.workspace?.businessHistory?.isBusy != true,
              let port = session.port as? any TaskGroupPersistencePort, let root = input.snapshot,
              input.target == root.occurrence.reference else { throw CoreTaskFailure.invalidInput }
        guard root.definition.kind == .oneTime, !root.definition.isRecycled else {
            throw TaskGroupFailure.unsupportedRoot
        }
        let generation = session.documentPortGeneration
        let selection = input.filterSelection, submission = input.origin?.commandSubmission
        let cancellation = ContentSearchCancellation()
        readCancellation = cancellation
        session.reportFeedback("core.task.complete-group.preparing")
        work = Task { [weak self, weak session] in
            guard let self else { return }
            defer { self.work = nil; self.readCancellation = nil }
            do {
                let snapshot = try await Self.io { try port.readTaskGroup(root.occurrence.reference, cancellation: cancellation) }
                guard let session, session.documentEditingAvailable, session.documentPortGeneration == generation,
                      !cancellation.isCancelled, !Task.isCancelled else { return }
                let request = try self.prepare(snapshot, root: root, in: session)
                self.pending = .init(request: request, selection: selection, submission: submission)
                session.reportFeedback("core.task.complete-group.committing")
                let result = try await Self.io { try port.commitTaskGroup(request, requiring: selection) }
                guard session.documentPortGeneration == generation else { return }
                self.accept(result, in: session)
            } catch {
                guard let session, session.documentEditingAvailable, session.documentPortGeneration == generation,
                      !cancellation.isCancelled else { return }
                session.reportFeedback(self.pending == nil ? Self.failure(error) : "core.tasks.uncertain")
            }
        }
    }

    private func prepare(_ snapshot: TaskGroupSnapshot, root: TaskAggregateSnapshot, in session: CoreTaskSession) throws -> TaskGroupRequest {
        guard !session.hasPendingWrite, session.calendar.workspace?.businessHistory?.isBusy != true,
              snapshot.root == root.occurrence.reference,
              let current = snapshot.nodes.first(where: { $0.occurrence.reference == snapshot.root }),
              current.occurrence == root.occurrence, current.lifecycle == root.definition.lifecycle else { throw TaskGroupFailure.staleTree }
        let targets = snapshot.nodes.filter { $0.lifecycle?.isRecycled != true && [.pending, .inProgress].contains($0.occurrence.state) }
            .map(\.occurrence.reference)
        guard allowsWrite(targets, in: session) else { throw CoreContentFailure.dirtyDraft }
        let time = try clock()
        return try snapshot.prepare(reference: .init(library: session.library, invocation: .fresh(), request: .fresh()),
            fact: .init(occurredAt: .known(time), recordedAt: time, source: .user))
    }

    private func allowsWrite(_ targets: [OccurrenceRef], in session: CoreTaskSession) -> Bool {
        targets.allSatisfy { !session.definitions.hasDirtyDraft($0.task) }
    }

    func recover(retry: Bool, submission: CoreCommandSubmission?, in session: CoreTaskSession) throws {
        guard !recoveryIsBlocked else {
            session.reportFeedback("core.task.complete-group.committing")
            throw CoreTaskFailure.reportedFailure
        }
        guard work == nil, session.documentEditingAvailable, let pending,
              let port = session.port as? any TaskGroupPersistencePort else { throw CoreTaskFailure.unresolvedRequest }
        let request = pending.request, selection = pending.selection, generation = session.documentPortGeneration
        session.reportFeedback("core.task.complete-group.committing")
        work = Task { [weak self, weak session] in
            guard let self, let session else { return }
            defer { self.work = nil }
            do {
                if let result = try await Self.io({ try port.resolveTaskGroup(request.reference) }) {
                    guard session.documentPortGeneration == generation else { return }
                    self.accept(result, submission: submission, in: session)
                } else if retry, submission.map(session.commandBuffer.matches) ?? true {
                    guard session.documentEditingAvailable, session.documentPortGeneration == generation else { return }
                    guard self.allowsWrite(request.proposal.edits.map(\.target), in: session) else {
                        session.reportFeedback("core.history.draftConflict"); return
                    }
                    let result = try await Self.io { try port.commitTaskGroup(request, requiring: selection) }
                    guard session.documentPortGeneration == generation else { return }
                    self.accept(result, submission: submission, in: session)
                } else { session.reportFeedback("core.tasks.uncertain") }
            } catch { session.reportFeedback("core.tasks.uncertain") }
        }
    }

    private func accept(_ outcome: CommitOutcome<TaskGroupResult>, submission: CoreCommandSubmission? = nil,
                        in session: CoreTaskSession) {
        guard let intent = pending, session.documentEditingAvailable else { return }
        let reference: CommitRequestRef, output: TaskGroupResult, changed: Bool
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            reference = receipt.request; output = receipt.output; changed = true
        case .noChange(let result):
            reference = result.request; output = result.output; changed = false
        case .rejected:
            pending = nil; session.reportFeedback("core.tasks.conflict"); return
        case .indeterminate:
            session.reportFeedback("core.tasks.uncertain"); return
        }
        guard reference == intent.request.reference, intent.request.accepts(output, changed: changed) else {
            session.reportFeedback("core.tasks.uncertain"); return
        }
        pending = nil
        let refreshed = !changed || session.refreshAfterTaskGroup(output.changed.map(\.occurrence.reference))
        if let original = intent.submission { session.commandBuffer.acknowledge(original) }
        if let submission { session.commandBuffer.acknowledge(submission) }
        session.reportFeedback(refreshed ? (changed ? "core.task.complete-group.saved" : "core.task.complete-group.unchanged") :
            "core.tasks.savedRefreshFailed")
    }

    static func failure(_ error: Error) -> String {
        switch error {
        case TaskGroupFailure.unsupportedRoot: "core.task.complete-group.unsupported"
        case TaskGroupFailure.staleTree: "core.tasks.conflict"
        case CoreContentFailure.dirtyDraft: "core.history.draftConflict"
        default: "core.task.complete-group.failed"
        }
    }

    private nonisolated static func io<Value: Sendable>(_ operation: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await Task.detached(operation: operation).value
    }
}

extension CoreTaskSession {
    func refreshAfterTaskGroup(_ references: [OccurrenceRef]) -> Bool {
        onConfirmedContentChange?()
        do {
            try refresh()
            for reference in references { try refreshCleanDraft(reference) }
            return true
        } catch { return false }
    }
}
