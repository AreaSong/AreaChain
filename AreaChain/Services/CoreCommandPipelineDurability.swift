import ApplicationCore
import CoreContracts
import Foundation

extension CoreCommandPipeline {
    func startJournal(_ intent: PipelineRunIntent, submission: CoreCommandSubmission?, journal: CorePipelineJournal,
                      in workspace: CoreWorkspaceSession) {
        setRunning()
        activeJournalRun = intent.id
        // 当登记回执不明时，原输入和运行身份仍留在当前会话。
        context = makeContext(intent, submission: submission, workspace: workspace)
        work = Task {
            defer { self.finishJournalWork() }
            do {
                let saved = try await journal.begin(intent)
                try await self.runSaved(saved, submission: submission, resume: false, in: workspace)
            } catch { await self.journalFailure(error, in: workspace) }
        }
    }

    private func makeContext(_ intent: PipelineRunIntent, submission: CoreCommandSubmission?, workspace: CoreWorkspaceSession,
                             terminal: (CommandRegistration, any CorePipelineAction)? = nil) -> CorePipelineContext? {
        guard let search = workspace.search else { return nil }
        let live = CorePipelineContext(id: intent.id, submission: submission, library: intent.query.query.library,
            taskPort: workspace.tasks.documentPortGeneration, searchPort: search.portGeneration,
            query: intent.query.query, time: intent.submittedAt, searchBudget: intent.query.budget)
        var context = live
        if intent.query.query.hasFilters {
            context.durableSearch = { [weak self, weak workspace] in
                guard let self, let workspace, self.matches(live, in: workspace),
                      let journal = self.journal, let run = journal.selected, run.intent == intent else {
                    throw CorePipelineFailure.sessionChanged
                }
                return try await journal.readSearch(run.version)
            }
        }
        context.durableWrite = { [weak self, weak workspace] in
            guard let self, let workspace, let terminal else { throw CorePipelineFailure.sessionChanged }
            return try await self.commitSaved(live, terminal: terminal, in: workspace)
        }
        return context
    }

    private func commitSaved(_ live: CorePipelineContext, terminal: (CommandRegistration, any CorePipelineAction),
                             in workspace: CoreWorkspaceSession) async throws -> CoreTaskWriteConfirmation {
        guard matches(live, in: workspace), matchesTerminal(terminal, in: workspace),
              let journal, var saved = journal.selected, saved.intent.id == live.id else {
            throw CorePipelineFailure.sessionChanged
        }
        try Task.checkCancellation()
        if saved.prepared == nil { saved = try await journal.update(.prepare, from: saved) }
        if saved.phase == .rejected { throw PipelineRunError.staleTarget }
        try Task.checkCancellation()
        guard matches(live, in: workspace), matchesTerminal(terminal, in: workspace),
              let prepared = saved.prepared, !workspace.tasks.hasPendingWrite else {
            throw CorePipelineFailure.sessionChanged
        }
        request = prepared.reference
        let confirmed = try await journal.update(.commit, from: saved)
        guard let result = confirmed.result else { throw PipelineRunFailure.invalidReply }
        if case .rejected = result { throw CoreTaskFailure.rejected }
        guard confirmed.phase == .completed else { throw PipelineRunFailure.invalidReply }
        let refreshed = refreshConfirmedTask(prepared, result: result, in: workspace)
        return .init(outcome: result, refreshed: refreshed)
    }

    private func matchesTerminal(_ terminal: (CommandRegistration, any CorePipelineAction), in workspace: CoreWorkspaceSession) -> Bool {
        let (registration, action) = terminal
        return action.registration == registration && action.supportsPipeline &&
            workspace.registry.action(for: .init(registration.contract.id)) === action
    }

    private func runSaved(_ initial: PipelineRunSnapshot, submission: CoreCommandSubmission?, resume: Bool,
                          in workspace: CoreWorkspaceSession) async throws {
        let steps = initial.intent.steps, registered = try actions(for: steps, in: workspace)
        guard let journal, let last = steps.last, let action = registered.last,
              let live = makeContext(initial.intent, submission: submission, workspace: workspace, terminal: (last.registration, action)),
              matches(live, in: workspace) else {
            throw CorePipelineFailure.sessionChanged
        }
        activeJournalRun = initial.intent.id
        context = live; completedSteps = 0; request = initial.prepared?.reference
        if initial.phase != .waiting && !resume { project(initial, in: workspace); return }
        try Task.checkCancellation()
        if resume { _ = try await journal.update(.resume, from: initial) }
        let result = try await execute(steps, actions: registered, context: live, workspace: workspace)
        finish(result, in: workspace)
    }

    func usesJournal(_ operation: CorePipelineControlOperation, id: InvocationID?, explicit: Bool) -> Bool {
        guard let journal else { return false }
        if explicit || operation == .runs || operation == .select || operation == .resume || operation == .pause { return true }
        return id != nil && (id == journal.selected?.intent.id || id == journal.pendingBegin?.id || id == journal.unresolved ||
            (context?.durableWrite != nil && id == context?.id))
    }

    func journalControl(_ operation: CorePipelineControlOperation, id: InvocationID?, ticket: CorePipelineControlTicket?,
                        explicit: Bool, before: Int64?, submission: CoreCommandSubmission?, journal: CorePipelineJournal,
                        in workspace: CoreWorkspaceSession) -> CoreCommandResult {
        let id = id ?? terminalSelection(operation, journal: journal)
        guard validControl(operation, id: id, ticket: ticket, explicit: explicit, journal: journal) else {
            return .init(success: false, messageKey: "core.pipeline.sessionChanged")
        }
        if work == nil, let unknown = journal.unresolved, operation != .runs,
           unknown != id || (operation != .resolve && operation != .retry) {
            return .init(success: false, messageKey: "core.pipeline.storageUnknown")
        }
        if let work {
            if operation == .status, let activeJournalRun, id == activeJournalRun {
                acknowledge(submission, in: workspace)
                return feedback(success: true)
            }
            guard phase == .running, let activeJournalRun, id == activeJournalRun,
                  operation == .pause || operation == .cancel else { return feedback(success: false) }
            stopRequested = operation; stopSubmission = submission
            phase = .stopping; messageKey = "core.pipeline.stopping"
            work.cancel()
            return feedback(success: true)
        }
        guard operation == .runs || id != nil else { return .init(success: false, messageKey: "core.pipeline.noRun") }
        let presentation = journal.presentationGeneration
        work = Task {
            defer { self.finishJournalWork() }
            do {
                if operation == .runs {
                    try await journal.lists(before: before)
                    guard journal.presentationGeneration == presentation else { return }
                    journal.present(ifCurrent: presentation)
                    self.acknowledge(submission, in: workspace)
                    workspace.tasks.reportFeedback("core.pipeline.runs")
                } else if let id {
                    try await self.applyJournalControl(operation, id: id, ticket: ticket, submission: submission,
                        presentation: presentation, journal: journal, in: workspace)
                }
            } catch {
                switch operation {
                case .runs, .select, .status, .resolve:
                    self.controlReadFailure(error, in: workspace)
                default:
                    await self.journalFailure(error, in: workspace)
                }
            }
        }
        return .init(success: true, messageKey: "core.pipeline.checking")
    }

    private func terminalSelection(_ operation: CorePipelineControlOperation, journal: CorePipelineJournal) -> InvocationID? {
        operation == .status ? journal.selected?.intent.id : nil
    }

    private func validControl(_ operation: CorePipelineControlOperation, id: InvocationID?, ticket: CorePipelineControlTicket?,
                              explicit: Bool, journal: CorePipelineJournal) -> Bool {
        if let ticket {
            guard ticket.mount == journal.mount, ticket.version.id == id else { return false }
            if operation == .select { return journal.runs.contains { $0.version == ticket.version } }
            return id.flatMap(journal.currentTicket) == ticket
        }
        return explicit || id == runID || operation == .runs
    }

    private func applyJournalControl(_ operation: CorePipelineControlOperation, id: InvocationID, ticket: CorePipelineControlTicket?,
                                     submission: CoreCommandSubmission?, presentation: UUID,
                                     journal: CorePipelineJournal, in workspace: CoreWorkspaceSession) async throws {
        let isRecovery = journal.unresolved == id && operation == .resolve
        let observed: PipelineRunSnapshot?
        do { observed = try await journal.query(id, expected: isRecovery ? nil : ticket?.version) }
        catch { controlReadFailure(error, in: workspace); return }
        guard let saved = observed else {
            if operation == .retry, let pending = journal.pendingBegin, pending.id == id {
                _ = try actions(for: pending.steps, in: workspace)
                let stored = try await journal.begin(pending)
                try await runSaved(stored, submission: context?.submission, resume: false, in: workspace)
                if phase == .completed { acknowledge(submission, in: workspace) }
            } else { messageKey = "core.pipeline.notRecorded"; workspace.tasks.reportFeedback(feedback(success: false)) }
            return
        }
        if context?.id != id { context = nil }
        switch operation {
        case .status, .select, .resolve:
            project(saved, in: workspace)
            acknowledge(submission, in: workspace)
            if operation == .select || operation == .status { journal.present(ifCurrent: presentation) }
        case .resume, .retry:
            guard saved.phase == .waiting || saved.phase == .paused else {
                project(saved, in: workspace)
                if operation == .retry, saved.phase == .completed { acknowledge(submission, in: workspace) }
                return
            }
            setRunning()
            try await runSaved(saved, submission: context?.submission, resume: true, in: workspace)
            if phase == .completed { acknowledge(submission, in: workspace) }
        case .pause, .cancel:
            guard saved.phase == .waiting || (saved.phase == .paused && operation == .cancel) else {
                project(saved, in: workspace)
                workspace.tasks.reportFeedback("core.pipeline.stopTooLate")
                return
            }
            let stopped = try await journal.update(operation == .pause ? .pause : .cancel, from: saved)
            project(stopped, in: workspace)
            acknowledge(submission, in: workspace)
        case .runs, .close: break
        }
    }

    private func controlReadFailure(_ error: Error, in workspace: CoreWorkspaceSession) {
        let message = (error as? PipelineRunError) == .staleVersion ? "core.pipeline.sessionChanged" : "core.pipeline.readFailed"
        workspace.tasks.reportFeedback(.init(success: false, messageKey: message))
    }

    private func setRunning() {
        phase = .running; messageKey = "core.pipeline.running"; completedSteps = 0; request = nil
        stopRequested = nil; stopSubmission = nil
    }

    private func finishJournalWork() {
        activeJournalRun = nil; stopRequested = nil; stopSubmission = nil; work = nil
    }

    private func refreshConfirmedTask(_ request: LocalTaskRequest, result: CommitOutcome<TaskAggregateSnapshot>,
                                      in workspace: CoreWorkspaceSession) -> Bool {
        if case .noChange = result {} else { workspace.tasks.onConfirmedContentChange?() }
        return workspace.tasks.refreshAfterHistory(request.mutation.target)
    }

    private func project(_ saved: PipelineRunSnapshot, in workspace: CoreWorkspaceSession) {
        request = nil
        completedSteps = saved.phase == .completed ? 3 : saved.tasks != nil ? 2 : saved.search != nil ? 1 : 0
        switch saved.phase {
        case .waiting, .paused: phase = .paused; messageKey = "core.pipeline.paused"
        case .cancelled: phase = .cancelled; messageKey = "core.pipeline.cancelled"
        case .completed:
            phase = .completed
            if case .noChange = saved.result { messageKey = "core.pipeline.noChange" }
            else { messageKey = "core.pipeline.completed" }
            if let prepared = saved.prepared, let result = saved.result {
                let refreshed = refreshConfirmedTask(prepared, result: result, in: workspace)
                finish(.write(.init(outcome: result, refreshed: refreshed)), in: workspace)
                return
            }
        case .rejected:
            phase = .failed
            messageKey = saved.intent.query.query.hasFilters && saved.result == .rejected(.expectedStateMismatch)
                ? "core.pipeline.staleFiltered" : "core.tasks.conflict"
        }
        workspace.tasks.reportFeedback(feedback(success: saved.phase == .completed))
    }

    private func journalFailure(_ error: Error, in workspace: CoreWorkspaceSession) async {
        if journal?.unresolved != nil {
            phase = .unknown; messageKey = "core.pipeline.storageUnknown"
            workspace.tasks.reportFeedback(feedback(success: false))
            return
        }
        if let journal, let saved = journal.selected, saved.intent.id == activeJournalRun,
           saved.phase == .completed || saved.phase == .rejected || saved.phase == .cancelled {
            project(saved, in: workspace); return
        }
        if let journal, let saved = journal.selected, saved.intent.id == activeJournalRun, let stopRequested {
            if let settled = try? await journal.update(stopRequested == .pause ? .pause : .cancel, from: saved) {
                project(settled, in: workspace)
                acknowledge(stopSubmission, in: workspace)
                return
            }
            if journal.unresolved != nil {
                phase = .unknown; messageKey = "core.pipeline.storageUnknown"
                workspace.tasks.reportFeedback(feedback(success: false)); return
            }
            if let current = try? await journal.query(saved.intent.id) { project(current, in: workspace); return }
        }
        // 已确认的运行仍保留已完成步骤，等待用户明确继续。失败的读取没有被当成成功缓存。
        stop(error, in: workspace)
        if (error as? PipelineRunError) == .staleTarget {
            messageKey = "core.pipeline.staleMatch"
            workspace.tasks.reportFeedback(feedback(success: false))
        }
        if (error as? PipelineRunError) == .staleVersion {
            messageKey = "core.pipeline.sessionChanged"
            workspace.tasks.reportFeedback(feedback(success: false))
        }
        if (error as? PipelineRunError) == .unavailableTag {
            messageKey = "content.search.unavailableTag"
            workspace.tasks.reportFeedback(feedback(success: false))
        }
    }
}
