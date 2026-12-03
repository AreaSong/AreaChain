import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

struct CoreBusinessHistoryQuery {
    var keyword: String?
    var limit = 20
}

extension CoreWorkspaceSession {
    func installBusinessHistory(_ port: (any BusinessHistoryPersistencePort)?) {
        guard businessHistory?.isBusy != true else { return }
        guard let port else { businessHistory = nil; return }
        if let businessHistory { businessHistory.replace(port) }
        else { businessHistory = .init(port: port, workspace: self) }
    }
}

/// 只跟踪原请求和当前投影。分支与前像都由同库事务保存。
@MainActor @Observable
final class CoreBusinessHistorySession {
    private var port: any BusinessHistoryPersistencePort
    private weak var workspace: CoreWorkspaceSession?
    private(set) var snapshot: BusinessHistorySnapshot?
    private(set) var filter = CoreBusinessHistoryQuery()
    private(set) var pending: BusinessHistoryCommand?
    private(set) var pendingGroup: TaskGroupHistoryCommand?
    private(set) var pendingParent: TaskParentHistoryCommand?
    var pendingReference: CommitRequestRef? { pending?.reference ?? pendingGroup?.reference ?? pendingParent?.reference }
    private(set) var work: Task<Void, Never>?
    private(set) var messageKey = "core.history.ready"
    private var pendingInput: CoreCommandSubmission?
    var isPresented = false
    var isBusy: Bool { work != nil || pendingReference != nil }

    init(port: any BusinessHistoryPersistencePort, workspace: CoreWorkspaceSession) {
        self.port = port; self.workspace = workspace
    }

    func replace(_ port: any BusinessHistoryPersistencePort) {
        guard !isBusy else { return }
        self.port = port; snapshot = nil; isPresented = false
    }

    func invoke(_ operation: CoreBusinessHistoryOperation, command: CoreCommandSubmission?,
                reference: CommitRequestRef? = nil, filter: CoreBusinessHistoryQuery = .init()) -> CoreCommandResult {
        guard work == nil, let workspace else { return .init(success: false, messageKey: "core.history.processing") }
        guard pendingReference == nil || operation == .history || operation == .resolve || operation == .retry else {
            return .init(success: false, messageKey: "core.history.uncertain")
        }
        let port = port
        work = Task {
            defer { self.work = nil }
            do {
                switch operation {
                case .history:
                    self.snapshot = try await Self.io { try port.readBusinessHistory() }
                    self.filter = filter
                    self.isPresented = true
                    self.report("core.history.ready", command: command, acknowledged: true)
                case .undo, .redo:
                    try await self.change(operation == .undo ? .undo : .redo, command: command, workspace: workspace)
                case .resolve, .retry:
                    try await self.recover(operation, reference: reference, submission: command)
                }
            } catch { self.report(self.pendingReference == nil ? "core.history.failed" : "core.history.uncertain", command: command) }
        }
        messageKey = "core.history.processing"
        return .init(success: true, messageKey: messageKey)
    }

    private func change(_ direction: BusinessHistoryDirection, command: CoreCommandSubmission?, workspace: CoreWorkspaceSession) async throws {
        let port = port
        let history = try await Self.io { try port.readBusinessHistory() }
        snapshot = history
        if case .readyTaskGroup(let target) = history.availability(direction) {
            try await changeGroup(target, direction: direction, command: command, workspace: workspace)
            return
        }
        if case .readyTaskParent(let target) = history.availability(direction) {
            try await changeParent(target, direction: direction, command: command, workspace: workspace)
            return
        }
        guard case .ready(let candidate) = history.availability(direction) else {
            isPresented = true
            if case .blocked(let event) = history.availability(direction) {
                messageKey = "core.history.blocked"
                workspace.tasks.reportFeedback(.init(success: false, messageKey: messageKey,
                    messageArguments: [Self.effectTitle(event.kind, locale: .init(identifier: workspace.searchLocaleIdentifier))]))
            } else { report(direction == .undo ? "core.history.noUndo" : "core.history.noRedo", command: command) }
            return
        }
        guard command.map(workspace.tasks.commandBuffer.matches) ?? true else { return }
        guard allowsChange(candidate.current, in: workspace) else {
            report("core.history.draftConflict", command: command)
            return
        }
        let request = try BusinessHistoryCommand(reference: .init(library: workspace.library, invocation: .fresh(), request: .fresh()),
            direction: direction, candidate: candidate, newRevision: .fresh(),
            newContentRevision: candidate.current.document.map { _ in .fresh() }, time: Instant(Date()))
        pending = request
        pendingInput = command
        let result = try await Self.io { try port.commitBusinessHistory(request) }
        await accept(result, reference: request.reference, expected: request, command: command)
    }

    private func recover(_ operation: CoreBusinessHistoryOperation, reference: CommitRequestRef?,
                         submission: CoreCommandSubmission?) async throws {
        guard let workspace, let ref = reference ?? pendingReference, pendingReference == nil || pendingReference == ref else {
            report("core.history.noRequest", command: submission); return
        }
        let port = port
        if let pendingGroup {
            try await recoverGroup(pendingGroup, retry: operation == .retry, submission: submission, workspace: workspace)
            return
        }
        if let pendingParent {
            try await recoverParent(pendingParent, retry: operation == .retry, submission: submission, workspace: workspace)
            return
        }
        if let result = try await Self.io({ try port.resolveBusinessHistory(ref) }) {
            if pending == nil, result == .rejected(.requestIdentityMismatch), let groups = port as? any TaskGroupHistoryPersistencePort,
               let grouped = try await Self.io({ try groups.resolveTaskGroupHistory(ref) }), grouped != .rejected(.requestIdentityMismatch) {
                await acceptGroup(grouped, reference: ref, submission: submission)
                return
            }
            if pending == nil, result == .rejected(.requestIdentityMismatch), let parents = port as? any TaskParentHistoryPersistencePort,
               let parent = try await Self.io({ try parents.resolveTaskParentHistory(ref) }), parent != .rejected(.requestIdentityMismatch) {
                await acceptParent(parent, reference: ref, submission: submission)
                return
            }
            await accept(result, reference: ref, expected: pending, command: submission)
        } else if operation == .retry, let request = pending, submission.map(workspace.tasks.commandBuffer.matches) ?? true {
            guard allowsChange(request.candidate.current, in: workspace) else {
                report("core.history.draftConflict", command: submission); return
            }
            let result = try await Self.io { try port.commitBusinessHistory(request) }
            await accept(result, reference: ref, expected: request, command: submission)
        } else { report("core.history.notRecorded", command: submission) }
    }

    private func changeParent(_ target: TaskParentHistoryCandidate, direction: BusinessHistoryDirection,
                              command: CoreCommandSubmission?, workspace: CoreWorkspaceSession) async throws {
        guard command.map(workspace.tasks.commandBuffer.matches) ?? true,
              allowsParentChange(in: workspace), let parents = port as? any TaskParentHistoryPersistencePort else {
            throw CoreTaskFailure.invalidInput
        }
        let request = try target.prepare(reference: .init(library: workspace.library, invocation: .fresh(), request: .fresh()),
            direction: direction, at: Instant(Date()))
        pendingParent = request; pendingInput = command
        let result = try await Self.io { try parents.commitTaskParentHistory(request) }
        await acceptParent(result, reference: request.reference, submission: command)
    }

    private func recoverParent(_ request: TaskParentHistoryCommand, retry: Bool, submission: CoreCommandSubmission?,
                               workspace: CoreWorkspaceSession) async throws {
        guard workspace.tasks.documentEditingAvailable, let parents = port as? any TaskParentHistoryPersistencePort else {
            throw CoreTaskFailure.invalidInput
        }
        if let result = try await Self.io({ try parents.resolveTaskParentHistory(request.reference) }) {
            await acceptParent(result, reference: request.reference, submission: submission)
        } else if retry, allowsParentChange(in: workspace), submission.map(workspace.tasks.commandBuffer.matches) ?? true {
            let result = try await Self.io { try parents.commitTaskParentHistory(request) }
            await acceptParent(result, reference: request.reference, submission: submission)
        } else { report("core.history.notRecorded", command: submission) }
    }

    private func allowsParentChange(in workspace: CoreWorkspaceSession) -> Bool {
        workspace.tasks.documentEditingAvailable && !workspace.tasks.hasPendingWrite &&
            !workspace.pipeline.requiresSettlement
    }

    private func acceptParent(_ outcome: CommitOutcome<TaskParentHistoryApplied>, reference: CommitRequestRef,
                              submission: CoreCommandSubmission?) async {
        guard let workspace, workspace.tasks.documentEditingAvailable else { return }
        let receipt: CommitReceipt<TaskParentHistoryApplied>
        switch outcome {
        case .committed(let value), .alreadyCommitted(let value): receipt = value
        case .rejected(let reason):
            pendingParent = nil; pendingInput = nil
            report(reason == .expectedStateMismatch ? "core.history.conflict" : "core.history.failed", command: submission)
            return
        case .indeterminate, .noChange: report("core.history.uncertain", command: submission); return
        }
        let value = receipt.output, command = value.command, target = command.candidate, event = value.event
        guard receipt.request == reference, command.reference == reference,
              pendingParent == nil || pendingParent == command,
              event.request == reference, event.commit == receipt.commit, event.kind.rawValue == command.direction.rawValue,
              event.source == target.source, event.object == target.assignment.child, event.occurrence == nil,
              event.id > 0, event.id - 1 == target.head, value.assignment.child == target.assignment.child,
              value.assignment.parent == target.destination, value.assignment.revision == command.newGraphRevision,
              value.assignment.revision != target.assignment.revision else {
            report("core.history.uncertain", command: submission); return
        }
        let original = pendingInput
        pendingParent = nil; pendingInput = nil
        let refreshed = workspace.tasks.taskParents.refreshAfterHistory(session: workspace.tasks)
        let source = port
        let fresh = try? await Self.io { try source.readBusinessHistory() }
        if let fresh { snapshot = fresh }
        if let original { workspace.tasks.commandBuffer.acknowledge(original) }
        let key = command.direction == .undo ? "core.history.undone" : "core.history.redone"
        report(refreshed != .failed && fresh != nil ? key : "core.tasks.savedRefreshFailed", command: submission, acknowledged: true)
    }

    private func changeGroup(_ target: TaskGroupHistoryCandidate, direction: BusinessHistoryDirection,
                             command: CoreCommandSubmission?, workspace: CoreWorkspaceSession) async throws {
        guard command.map(workspace.tasks.commandBuffer.matches) ?? true,
              workspace.tasks.documentEditingAvailable, let groups = port as? any TaskGroupHistoryPersistencePort else {
            throw CoreTaskFailure.invalidInput
        }
        guard allowsGroup(target, workspace: workspace) else {
            report("core.history.draftConflict", command: command); return
        }
        let request = try target.prepare(reference: .init(library: workspace.library, invocation: .fresh(), request: .fresh()),
            direction: direction, at: Instant(Date()))
        pendingGroup = request; pendingInput = command
        let result = try await Self.io { try groups.commitTaskGroupHistory(request) }
        await acceptGroup(result, reference: request.reference, submission: command)
    }

    private func recoverGroup(_ request: TaskGroupHistoryCommand, retry: Bool, submission: CoreCommandSubmission?,
                              workspace: CoreWorkspaceSession) async throws {
        guard workspace.tasks.documentEditingAvailable, let groups = port as? any TaskGroupHistoryPersistencePort else {
            throw CoreTaskFailure.invalidInput
        }
        if let result = try await Self.io({ try groups.resolveTaskGroupHistory(request.reference) }) {
            await acceptGroup(result, reference: request.reference, submission: submission)
        } else if retry, submission.map(workspace.tasks.commandBuffer.matches) ?? true {
            guard allowsGroup(request.candidate, workspace: workspace) else {
                report("core.history.draftConflict", command: submission); return
            }
            let result = try await Self.io { try groups.commitTaskGroupHistory(request) }
            await acceptGroup(result, reference: request.reference, submission: submission)
        } else { report("core.history.notRecorded", command: submission) }
    }

    private func allowsGroup(_ target: TaskGroupHistoryCandidate, workspace: CoreWorkspaceSession) -> Bool {
        !workspace.pipeline.requiresSettlement &&
            target.members.allSatisfy { workspace.tasks.allowsHistoryChange($0.current.occurrence) }
    }

    private func acceptGroup(_ outcome: CommitOutcome<TaskGroupHistoryApplied>, reference: CommitRequestRef,
                             submission: CoreCommandSubmission?) async {
        guard let workspace, workspace.tasks.documentEditingAvailable else { return }
        let receipt: CommitReceipt<TaskGroupHistoryApplied>
        switch outcome {
        case .committed(let value), .alreadyCommitted(let value): receipt = value
        case .rejected(let reason):
            pendingGroup = nil; pendingInput = nil
            report(reason == .expectedStateMismatch ? "core.history.conflict" : "core.history.failed", command: submission)
            return
        case .indeterminate, .noChange: report("core.history.uncertain", command: submission); return
        }
        let value = receipt.output, command = value.command, event = value.event
        guard receipt.request == reference, command.reference == reference, pendingGroup == nil || pendingGroup == command,
              event.request == reference, event.commit == receipt.commit, event.kind.rawValue == command.direction.rawValue,
              event.source == command.candidate.source, event.object == command.candidate.root, event.occurrence == nil,
              event.id > 0, event.id - 1 == command.candidate.head, matchesGroupHistory(value) else {
            report("core.history.uncertain", command: submission); return
        }
        let original = pendingInput
        pendingGroup = nil; pendingInput = nil
        let refreshed = workspace.tasks.refreshAfterTaskGroup(value.output.map(\.occurrence.reference))
        let source = port
        let fresh = try? await Self.io { try source.readBusinessHistory() }
        if let fresh { snapshot = fresh }
        if let original { workspace.tasks.commandBuffer.acknowledge(original) }
        let key = command.direction == .undo ? "core.history.undone" : "core.history.redone"
        report(refreshed && fresh != nil ? key : "core.tasks.savedRefreshFailed", command: submission, acknowledged: true)
    }

    private func matchesGroupHistory(_ value: TaskGroupHistoryApplied) -> Bool {
        let command = value.command, targets = command.candidate.members.map(\.current.occurrence)
        guard !targets.isEmpty, Set(targets).count == targets.count, targets == value.output.map(\.occurrence.reference),
              targets == command.edits.map(\.target) else { return false }
        let source = snapshot?.events.first { $0.id == command.candidate.source }
        if let source, source.kind != .taskGroup { return false }
        return zip(value.output, zip(command.candidate.members, command.edits)).allSatisfy { item, input in
            let (member, edit) = input
            guard item.occurrence.reference.task.library == command.reference.library, item.occurrence.revision == edit.newRevision,
                  edit.newRevision != member.current.revision, item.definition.lifecycle?.revision == member.lifecycle,
                  !item.definition.isRecycled, let last = item.occurrence.facts.last, let restoration = last.restoration,
                  restoration.original.library == command.reference.library,
                  source?.request.map({ $0 == restoration.original }) ?? true else { return false }
            return last.command == .historyRestore && last.time.source == .user &&
                last.time.occurredAt == .known(command.time) && last.time.recordedAt == command.time
        }
    }

    private func accept(_ outcome: CommitOutcome<BusinessHistoryApplied>, reference: CommitRequestRef,
                        expected: BusinessHistoryCommand?, command: CoreCommandSubmission?) async {
        let receipt: CommitReceipt<BusinessHistoryApplied>
        switch outcome {
        case .committed(let value), .alreadyCommitted(let value): receipt = value
        case .rejected(let reason):
            pending = nil; pendingInput = nil
            let key: String
            switch reason {
            case .expectedStateMismatch: key = "core.history.conflict"
            case .referenceUnavailable: key = "core.history.referenceUnavailable"
            default: key = "core.history.failed"
            }
            report(key, command: command)
            return
        case .indeterminate, .noChange:
            report("core.history.uncertain", command: command)
            return
        }
        let value = receipt.output, request = value.command, event = value.event
        guard request.reference == reference, receipt.request == reference, pending == nil || pending == request, expected == nil || expected == request,
              event.request == request.reference, event.commit == receipt.commit, event.kind.rawValue == request.direction.rawValue,
              event.source == request.candidate.source, event.object == request.candidate.current.object,
              event.id > 0, event.id - 1 == request.candidate.head,
              matches(value) else {
            report("core.history.uncertain", command: command)
            return
        }
        let original = pendingInput
        pending = nil; pendingInput = nil
        let currentUpdated = await refreshCurrent(request.candidate.current, occurrence: event.occurrence)
        let port = port
        let fresh = try? await Self.io { try port.readBusinessHistory() }
        if let fresh { snapshot = fresh }
        let key = request.direction == .undo ? "core.history.undone" : "core.history.redone"
        if let original { workspace?.tasks.commandBuffer.acknowledge(original) }
        report(fresh != nil && currentUpdated ? key : "core.tasks.savedRefreshFailed", command: command, acknowledged: true)
        if case .collection = request.candidate.current {} else { workspace?.tasks.onConfirmedContentChange?() }
    }

    private func matches(_ value: BusinessHistoryApplied) -> Bool {
        let request = value.command, event = value.event
        switch (request.candidate.current, value.output) {
        case (.collection(let target), .collection(let collection)):
            return event.occurrence == nil && event.previousTitle != nil && event.title?.utf8.elementsEqual(collection.title.utf8) == true &&
                !collection.isDeleted && collection.protection == .ordinary &&
                collection.reference == .init(object: target.object, revision: request.newRevision) && collection.reference != target
        case (.occurrence(let target), .occurrence(let task)):
            guard let last = task.occurrence.facts.last, let restored = last.restoration else { return false }
            let visibleSource = snapshot?.events.first(where: { $0.id == request.candidate.source })?.request
            return task.occurrence.reference == target.occurrence && task.occurrence.revision == request.newRevision &&
                task.occurrence.revision != target.revision &&
                event.occurrence == target.occurrence && event.previousState == restored.expected.state && event.state == restored.restored.state &&
                task.occurrence.state == restored.restored.state && event.title?.utf8.elementsEqual(task.definition.title.utf8) == true &&
                restored.original.library == request.reference.library && (visibleSource.map { $0 == restored.original } ?? true) &&
                last.command == .historyRestore && last.time.source == .user &&
                last.time.occurredAt == .known(request.time) && last.time.recordedAt == request.time
        case (.taskDescription(let execution, let target), .taskDescription(let task)):
            return task.occurrence.reference == execution.occurrence && task.occurrence.revision == execution.revision &&
                event.occurrence == execution.occurrence && event.title?.utf8.elementsEqual(task.definition.title.utf8) == true &&
                matchesDocument(.init(metadata: task.definition.reference, content: task.document.version), target: target, request: request)
        case (.taskPriority(let target), .taskPriority(let task)):
            let original = snapshot?.events.first { $0.id == request.candidate.source }
            let expected = request.direction == .undo ? original?.previousPriority : original?.priority
            let previous = request.direction == .undo ? original?.priority : original?.previousPriority
            return task.definition.reference == .init(object: target.object, revision: request.newRevision) &&
                request.newRevision != target.revision && request.newContentRevision == nil && event.occurrence == task.occurrence.reference &&
                event.priority == task.definition.priority && event.previousPriority != nil && event.previousPriority != event.priority &&
                (expected.map { $0 == event.priority } ?? true) && (previous.map { $0 == event.previousPriority } ?? true)
        case (.taskReminders(let target), .taskReminders(let task)):
            return matchesTimingChange(value, target: target, task: task, fields: (\.previousReminders, \.reminders),
                                       actual: task.occurrence.timing.reminders)
        case (.taskSchedule(let target), .taskSchedule(let task)):
            return matchesTimingChange(value, target: target, task: task, fields: (\.previousSchedule, \.schedule),
                                       actual: task.occurrence.timing.schedule)
        case (.taskDefinition(let target), .taskDefinition(let content)):
            return event.occurrence == nil && event.title?.utf8.elementsEqual(content.definition.title.utf8) == true &&
                (event.priority.map { $0 == content.definition.priority } ?? true) &&
                matchesDocument(.init(metadata: content.definition.reference, content: content.document.version), target: target, request: request)
        case (.recordContent(let target), .recordContent(let record)):
            return event.occurrence == nil && record.metadata.protection == .ordinary && RecordMetadata.literalTitleEqual(event.title, record.metadata.title) &&
                record.metadata.reference.revision == request.newRevision &&
                matchesDocument(.init(metadata: record.metadata.reference, content: record.document.version), target: target, request: request)
        default: return false
        }
    }

    private func matchesTimingChange<Value: Equatable>(
        _ value: BusinessHistoryApplied, target: OccurrenceRevisionRef, task: TaskAggregateSnapshot,
        fields: (before: KeyPath<BusinessHistoryEvent, Value?>, after: KeyPath<BusinessHistoryEvent, Value?>), actual: Value
    ) -> Bool {
        let request = value.command, event = value.event
        let before = event[keyPath: fields.before], after = event[keyPath: fields.after]
        let original = snapshot?.events.first { $0.id == request.candidate.source }
        let expected = original?[keyPath: request.direction == .undo ? fields.before : fields.after]
        let previous = original?[keyPath: request.direction == .undo ? fields.after : fields.before]
        return task.occurrence.reference == target.occurrence && task.occurrence.revision == request.newRevision &&
            request.newRevision != target.revision && request.newContentRevision == nil && event.occurrence == target.occurrence &&
            after == actual && before != nil && before != after && event.title?.utf8.elementsEqual(task.definition.title.utf8) == true &&
            (expected.map { $0 == after } ?? true) && (previous.map { $0 == before } ?? true)
    }

    private func matchesDocument(_ actual: EditedDocumentRevisionRef, target: EditedDocumentRevisionRef, request: BusinessHistoryCommand) -> Bool {
        guard let proposed = request.newContentRevision, actual.metadata.object == target.metadata.object,
              actual.content.object == target.content.object, actual != target else { return false }
        return (actual.metadata.revision == target.metadata.revision || actual.metadata.revision == request.newRevision) &&
            (actual.content.contentRevision == target.content.contentRevision || actual.content.contentRevision == proposed)
    }

    private func allowsChange(_ target: BusinessHistoryTarget, in workspace: CoreWorkspaceSession) -> Bool {
        guard !workspace.pipeline.requiresSettlement else { return false }
        switch target {
        case .collection(let reference): return workspace.collections?.allowsHistoryChange(reference.object) != false
        case .occurrence(let reference), .taskReminders(let reference), .taskSchedule(let reference),
             .taskDescription(let reference, _):
            return workspace.tasks.allowsHistoryChange(reference.occurrence)
        case .taskPriority(let reference): return workspace.tasks.allowsPriorityHistory(reference.object)
        case .taskDefinition(let reference): return workspace.tasks.allowsPriorityHistory(reference.metadata.object)
        case .recordContent(let reference): return workspace.records.allowsHistoryChange(reference.metadata.object)
        }
    }

    private func refreshCurrent(_ target: BusinessHistoryTarget, occurrence: OccurrenceRef?) async -> Bool {
        switch target {
        case .collection(let reference): return await workspace?.collections?.refreshAfterHistory(reference.object) ?? true
        case .occurrence(let reference), .taskReminders(let reference), .taskSchedule(let reference),
             .taskDescription(let reference, _):
            return workspace?.tasks.refreshAfterHistory(reference.occurrence) ?? false
        case .taskPriority: return occurrence.map { workspace?.tasks.refreshAfterHistory($0, allExecutionDrafts: true) ?? false } ?? false
        case .taskDefinition(let reference): return workspace?.tasks.refreshAfterDefinitionChange(reference.metadata.object) ?? false
        case .recordContent(let reference): return workspace?.records.refreshAfterHistory(reference.metadata.object) ?? false
        }
    }

    private func report(_ key: String, command: CoreCommandSubmission?, acknowledged: Bool = false) {
        messageKey = key
        if acknowledged, let command { workspace?.tasks.commandBuffer.acknowledge(command) }
        workspace?.tasks.reportFeedback(.init(success: acknowledged, messageKey: key))
    }

    static func effectTitle(_ kind: BusinessEffectKind, locale: Locale) -> String {
        L10n.string(String.LocalizationValue("core.history.effect." + kind.rawValue), locale: locale)
    }

    func visibleEvents(locale: Locale) -> [BusinessHistoryEvent] {
        let events = snapshot?.events ?? []
        guard let keyword = filter.keyword, !keyword.isEmpty else { return Array(events.prefix(filter.limit)) }
        return Array(events.lazy.filter { event in
            [Self.effectTitle(event.kind, locale: locale), event.previousTitle, event.title].compactMap { $0 }.contains { value in
                value.range(of: keyword, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) != nil
            }
        }.prefix(filter.limit))
    }

    private nonisolated static func io<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(operation: operation).value
    }
}
