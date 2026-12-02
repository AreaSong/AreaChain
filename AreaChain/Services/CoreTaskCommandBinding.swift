import ApplicationCore
import CoreContracts
import Domain

extension CoreTaskSession {
    func submitStandaloneTaskCommand(_ pipeline: CommandPipeline, source: String, submission: CoreCommandSubmission) throws -> Bool {
        let group = registry.action(for: CoreTaskGroupAction.actionID) as? CoreTaskGroupAction
        let registrations = CoreTaskOperation.allCases.map(\.registration) + (group.map { [$0.registration] } ?? [])
        let bound = try CommandBinder.bind(pipeline, registrations: registrations)
        guard bound.steps.count == 1, let step = bound.steps.first else { throw CoreTaskFailure.invalidInput }
        if let group, step.registration == group.registration {
            let result = try group.performCommand(step, source: source)
            reportFeedback(result)
            return result.success
        }
        guard let operation = CoreTaskOperation(rawValue: step.registration.contract.id) else { throw CoreTaskFailure.invalidInput }
        var prepared = try input(for: step)
        prepared.origin = .command(source: source, submission: submission)
        return invoke(operation, input: prepared)
    }

    func execute(_ operation: CoreTaskOperation, input: CoreTaskActionInput) throws {
        switch operation {
        case .open:
            try openCommandTarget(input)
        case .draftSave:
            try saveTaskEditor(input)
            if input.definitionDraft != nil { return }
        case .draftDiscard:
            guard documentEditingAvailable, !definitions.hasPending else { throw CoreTaskFailure.unresolvedRequest }
            if let ticket = input.reminderDiscard { try discardReminderDraft(ticket); break }
            if let object = input.definitionDraft, recycling.holds(object) {
                try discardHeldDraft(object, input: input)
                break
            }
            if let object = input.definitionDraft {
                guard !hasPendingWrite, editableSharedDrafts[object] != nil else { throw CoreTaskFailure.invalidInput }
                discardDefinitionDraft(object); break
            }
            guard let ref = input.target else { throw CoreTaskFailure.invalidInput }
            try discardOccurrenceDraft(ref)
        case .recycle, .restore, .inspectRecycled, .recycledList, .recycledMore:
            try recycling.execute(operation, input: input, session: self)
            if operation != .recycle && operation != .restore { finishCommand(input.origin) }
            return
        case .list, .refresh, .more:
            if try executeTaskList(operation, input: input) { return }
        case .reconnect:
            guard pipelineRequest == nil, !recurrence.hasPending, !definitions.hasPending, !recycling.hasPending,
                  !hasPendingReminder, !taskGroup.isBusy, blocksReconnect?() != true else {
                throw CorePipelineFailure.sessionChanged
            }
            guard let reconnect else { throw CoreTaskFailure.invalidInput }
            let replacement = try reconnect()
            try taskParents.replacePort(from: replacement)
            installReplacementPort(replacement)
            recurrence.replace(replacement)
            definitions.replace(replacement)
            recycling.replace(replacement)
            calendar.workspace?.installCalendar()
            registry.register(StandardActionCatalog.coreTaskActions(session: self))
            try refresh()
        case .resolve, .retry:
            if taskGroup.pending != nil {
                try taskGroup.recover(retry: operation == .retry, submission: input.origin?.commandSubmission, in: self)
                return
            }
            try settleTaskOperation(retry: operation == .retry)
        case .parent, .unparent:
            guard !hasPendingWrite else { throw CoreTaskFailure.unresolvedRequest }
            guard let target = input.target, operation != .parent || input.parent != nil else { throw CoreTaskFailure.invalidInput }
            try taskParents.change(target.task, to: operation == .parent ? input.parent : nil, input: input, session: self)
        case .childrenMore:
            try taskParents.loadMore(session: self)
        case .repeatRule, .pauseRepeat, .resumeRepeat, .endRepeat:
            try recurrence.change(operation, input: input, session: self)
            return
        case .create, .edit, .schedule, .reminders, .priority, .complete, .reopen, .start, .cancel, .skip, .fixRepeat:
            if operation == .priority, let item = input.quadrantPriorityItem, let workspace = quadrant.workspace {
                try workspace.moveQuadrantItem(item, priority: input.fields["priority"].flatMap(TaskPriority.init(rawValue:)),
                    origin: input.origin)
                return
            }
            try executeWrite(operation, input: input)
        }
        if operation.occurrenceCommand == nil, ![.create, .edit, .schedule, .reminders, .priority, .parent, .unparent, .fixRepeat].contains(operation) {
            finishCommand(input.origin)
        }
    }

    private func executeTaskList(_ operation: CoreTaskOperation, input: CoreTaskActionInput) throws -> Bool {
        if operation == .list {
            recycling.showActive()
            if CoreTaskRecurrenceInput.rangeKeys.contains(where: { input.fields[$0] != nil }) {
                try recurrence.list(CoreTaskRecurrenceInput.range(input.fields), filter: taskFilters.value(for: .allItems))
                planDayList = nil; reportListRefresh()
            } else {
                try list(planDay: input.fields["plan-day"], zone: input.fields["zone"])
                recurrence.clearRange()
            }
            revealTasks?()
        }
        if input.listScope == .tasks, usesTaskCatalog, calendar.workspace?.showsPlanLocation(.tab(.allItems)) == true {
            try readTaskCatalog(extending: operation == .more, command: input.origin?.commandSubmission)
            return true
        }
        if operation == .refresh {
            if recycling.showingRecycled, input.listScope == .tasks {
                try recycling.showRecycled(library: library)
                refreshSelectedTaskLifecycle()
            } else { try refresh(scope: input.listScope) }
        } else if operation == .more {
            try loadMore(scope: input.listScope)
        }
        return false
    }

    private func openCommandTarget(_ input: CoreTaskActionInput) throws {
        if let selection = input.filterSelection {
            guard let capable = port as? any TaskListFilterPersistencePort else { throw TaskPersistenceError.unavailable }
            try capable.verifyTaskListFilter(selection.evidence)
        }
        let command = input.origin?.commandSubmission
        if let item = input.planBrowseOpening, let attention = planCommandAttention, let workspace = attention.workspace {
            try workspace.openAttentionItem(item, command: command, in: attention)
        } else if let item = input.planBrowseOpening, let lane = activePlanBrowse, let workspace = lane.workspace {
            try workspace.openPlanItem(item, from: lane, command: command)
        } else { try openTaskEditor(input) }
    }

    private func settleTaskOperation(retry: Bool) throws {
        guard pipelineRequest == nil else { throw CoreTaskFailure.unresolvedRequest }
        if recycling.hasPending { try recycling.recover(retry: retry, session: self) }
        else if definitions.hasPending { try definitions.recover(retry: retry, session: self) }
        else if recurrence.hasPending { try recurrence.recover(retry: retry, session: self) }
        else if taskParents.pending != nil {
            if retry { try taskParents.retry(session: self) } else { try taskParents.resolve(session: self) }
        } else if retry {
            guard let request = pendingRequest else { throw CoreTaskFailure.invalidInput }
            if taskFilters.pendingSelection != nil, let resolved = try port.resolve(request.reference) {
                try accept(resolved, recovering: true)
            } else { try accept(commitPending(request), recovering: true) }
        } else { try resolve() }
    }

    func documentCommandTarget(_ word: CommandWord) throws -> TaskAggregateSnapshot { try target(word, context: nil) }
    /// 保留词法器的引号与引用信息；解析和领域冻结使用共享实现。
    func input(for step: BoundCommandStep, context: CommandTargetContext? = nil) throws -> CoreTaskActionInput {
        var input = CoreTaskActionInput()
        let frozen = context ?? currentTargetContext()
        for (key, values) in step.parameters {
            if key == "at" || key == "remind-at" {
                input.reminders = try values.map {
                    guard case .text(let value) = $0 else { throw CoreTaskFailure.invalidInput }
                    do { return try CoreTaskTimingInput.instant(value) } catch { throw CoreTaskFailure.invalidReminders }
                }
                continue
            }
            guard values.count == 1 else { throw CoreTaskFailure.invalidInput }
            switch values[0] {
            case .text(let value): input.fields[key] = value
            case .choice(let value) where key == "scope":
                if step.registration.contract.id == CoreTaskOperation.draftDiscard.rawValue, value == "reminders" { continue }
                guard let scope = CoreTaskListScope(rawValue: value) else { throw CoreTaskFailure.invalidInput }
                input.listScope = scope
            case .choice(let value) where key == "priority": input.fields[key] = value
            case .boolean(let value) where key == "clear":
                guard value else { throw CoreTaskFailure.invalidReminders }
                input.fields[key] = "true"
            case .boolean(let value) where key == "allow-skip":
                input.fields[key] = value ? "true" : "false"
            case .boolean(let value) where CoreTaskTimingInput.clearKeys.contains(key):
                if value { input.fields[key] = "true" }
            case .unsignedInteger(let version) where key == "version" && step.registration.contract.id == CoreTaskGroupAction.actionID.rawValue:
                guard version == step.registration.contract.version else { throw CoreTaskFailure.invalidInput }
            case .target(let word):
                if key == "series", case .lookup(let lookup) = try CommandTargetResolver.classify(word, in: .init(library: library)) {
                    input.recurrenceLookup = lookup
                    continue
                }
                if key == "parent" {
                    try rejectUnboundPlanAlias(word)
                    let parent = try target(word, context: frozen).definition
                    input.parent = parent.reference.object
                    input.parentLifecycle = parent.lifecycle?.revision
                    continue
                }
                guard key == "target" else { throw CoreTaskFailure.invalidInput }
                if try bindVisiblePlanTarget(word, operationID: step.registration.contract.id, input: &input) { continue }
                try rejectUnboundPlanAlias(word)
                if let operation = CoreTaskOperation(rawValue: step.registration.contract.id), operation.requiresRecycling {
                    input.expectedDefinition = try lifecycleTarget(word, operation: operation)
                    continue
                }
                if [CoreTaskOperation.draftSave.rawValue, CoreTaskOperation.draftDiscard.rawValue].contains(step.registration.contract.id) {
                    if step.registration.contract.id == CoreTaskOperation.draftDiscard.rawValue,
                       step.parameters["scope"] == [.choice("reminders")] {
                        input.reminderDiscard = try reminderDiscardTarget(word)
                        continue
                    }
                    let draft = try documentDraftTarget(word)
                    if recycling.holds(draft.object) || draft.baseline.definition.kind == .repeating || definitionEditing == draft.object {
                        input.definitionDraft = draft.object
                    } else {
                        let executions = editDrafts.filter { $0.value.shared === draft }.keys
                        if let editing, executions.contains(editing) { input.target = editing }
                        else if executions.count == 1 { input.target = executions.first }
                        else { throw CoreTaskFailure.invalidInput }
                    }
                    continue
                }
                if let operation = CoreTaskOperation(rawValue: step.registration.contract.id),
                   [.open, .edit, .priority].contains(operation),
                   let definition = try sharedCommandTarget(word, allowsOccurrence: operation != .open) {
                    input.definitionContent = definition
                    continue
                }
                let snapshot = try target(word, context: frozen)
                input.target = snapshot.occurrence.reference
                input.snapshot = snapshot
            default: throw CoreTaskFailure.invalidInput
            }
        }
        return input
    }

    private func rejectUnboundPlanAlias(_ word: CommandWord) throws {
        guard let location = commandPlanLocation, location.tab != .allItems else { return }
        switch try CommandTargetResolver.classify(word, in: .init(library: library)) {
        case .current, .selected: throw CoreTaskFailure.invalidInput
        case .lookup: return
        }
    }

    private func bindVisiblePlanTarget(_ word: CommandWord, operationID: String, input: inout CoreTaskActionInput) throws -> Bool {
        guard let operation = operationID == CoreTaskGroupAction.actionID.rawValue ? .complete : CoreTaskOperation(rawValue: operationID)
            else { return false }
        if operation == .open || (operation == .priority && activePlanBrowse === quadrant) {
            guard let item = try visiblePlanCommandItem(word) else { return false }
            if operation == .priority { input.quadrantPriorityItem = item; return true }
            if let location = commandPlanLocation {
                input.filterSelection = try captureCommandPlanSelection(item, at: location)
                if location == .tab(.allItems), operation == .open {
                    guard case .recorded(let snapshot) = item else { return false }
                    input.target = item.reference; input.snapshot = snapshot
                    return true
                }
            }
            input.planBrowseOpening = item
            return true
        }
        guard operation.occurrenceCommand != nil || [.schedule, .fixRepeat, .reminders].contains(operation) else { return false }
        if let item = try visiblePlanCommandItem(word) {
            if let location = commandPlanLocation {
                input.filterSelection = try captureCommandPlanSelection(item, at: location)
            }
            input.target = item.reference
            switch item {
            case .recorded(let snapshot): input.snapshot = snapshot
            case .derived(_, let selection): input.recurrenceTarget = selection
            }
            return true
        }
        guard case .lookup(.occurrence(let reference)) = try CommandTargetResolver.classify(word, in: .init(library: library)),
              let selection = recurrenceSelection(reference) else { return false }
        input.target = reference; input.recurrenceTarget = selection
        if commandPlanLocation == .tab(.allItems), listIsFiltered {
            input.filterSelection = try captureTaskListSelection(reference, from: .tab(.allItems))
        }
        return true
    }

    private func captureCommandPlanSelection(_ item: TaskRecurrencePlanItem, at location: CorePlanReadLocation) throws
        -> TaskListFilterSelection? {
        if let lane = activePlanBrowse, lane.location == location, let workspace = lane.workspace {
            return try captureTaskListSelection(item, source: workspace.planBrowseSource(lane))
        }
        return try captureTaskListSelection(item.reference, from: location)
    }

    private func visiblePlanCommandItem(_ word: CommandWord) throws -> TaskRecurrencePlanItem? {
        if let attention = planCommandAttention {
            return try attention.explicitItem(word, library: library)
        }
        if let lane = activePlanBrowse { return try lane.taskCommandItem(word, library: library) }
        if listIsFiltered, calendar.navigation?.selectedTab == .allItems,
           case .lookup(.occurrence(let ref)) = try CommandTargetResolver.classify(word, in: .init(library: library)) {
            return recurrence.item(ref) ?? visibleItems.first { $0.occurrence.reference == ref }.map(TaskRecurrencePlanItem.recorded)
        }
        return nil
    }

    private func lifecycleTarget(_ word: CommandWord, operation: CoreTaskOperation) throws -> ObjectRevisionRef {
        guard case .lookup(let lookup) = try CommandTargetResolver.classify(word, in: .init(library: library)) else {
            throw CoreTaskFailure.invalidInput
        }
        if case .occurrence = lookup { throw CoreTaskFailure.invalidInput }
        let content = try operation == .recycle ? definitions.read(lookup, library: library) : recycling.archived(lookup, library: library)
        return content.definition.reference
    }

    private func reminderDiscardTarget(_ word: CommandWord) throws -> CoreTaskReminderDiscardTicket {
        guard case .lookup(.occurrence(let reference)) = try CommandTargetResolver.classify(word, in: .init(library: library)),
              let draft = reminderDrafts[reference], draft.isDirty else { throw CoreTaskFailure.invalidInput }
        return .init(reference: reference, draft: draft, session: self)
    }

    func documentDraftTarget(_ word: CommandWord) throws -> CoreTaskSharedDraft {
        guard documentEditingAvailable else { throw CoreTaskFailure.invalidInput }
        let selection = try CommandTargetResolver.classify(word, in: .init(library: library))
        let matches: [CoreTaskSharedDraft]
        switch selection {
        case .current: matches = activeSharedDraft.map { [$0] } ?? []
        case .selected: throw CoreTaskFailure.invalidInput
        case .lookup(.occurrence(let ref)): matches = editDrafts[ref].map { [$0.shared] } ?? []
        case .lookup(.definition(let ref)): matches = definitions.drafts[ref].map { [$0] } ?? []
        case .lookup(.name(let title)):
            matches = definitions.drafts.values.filter { $0.title == title || $0.baseline.definition.title == title }
        }
        guard matches.count == 1, let draft = matches.first else { throw CoreTaskFailure.invalidInput }
        return draft
    }

    func sharedCommandTarget(_ word: CommandWord, allowsOccurrence: Bool) throws -> TaskDefinitionContent? {
        guard definitions.isAvailable else { return nil }
        switch try CommandTargetResolver.classify(word, in: .init(library: library)) {
        case .current:
            if let object = definitionEditing ?? activeEditDraft.flatMap({ $0.baseline.definition.kind == .repeating ? $0.shared.object : nil }) {
                return try definitions.read(.definition(object), library: library)
            }
            return nil
        case .selected: return nil
        case .lookup(.occurrence(let reference)):
            guard allowsOccurrence else { return nil }
            let content = try definitions.read(.occurrence(reference), library: library)
            return content.definition.kind == .repeating ? content : nil
        case .lookup(let lookup):
            let content = try definitions.read(lookup, library: library)
            return content.definition.kind == .repeating ? content : nil
        }
    }

    private func currentTargetContext() -> CommandTargetContext {
        let current = activeEditDraft.map { [TaskTargetCandidate.occurrence($0.baseline.occurrence)] } ?? []
        return .init(definitions: [], current: current, selected: [])
    }

    private func target(_ word: CommandWord, context supplied: CommandTargetContext?) throws -> TaskAggregateSnapshot {
        let scope = LibraryScope(library: library)
        let context = supplied ?? currentTargetContext()
        let candidates: [TaskTargetCandidate]
        switch try CommandTargetResolver.classify(word, in: scope) {
        case .lookup(let lookup): return try readTarget(lookup)
        case .current:
            if let draft = activeEditDraft {
                let actual = try readTarget(.occurrence(draft.baseline.occurrence.reference))
                guard actual.definition.lifecycle?.revision == draft.baseline.definition.lifecycle?.revision else {
                    throw CoreTaskFailure.invalidInput
                }
            }
            candidates = context.current
        case .selected: candidates = context.selected
        }
        let selected = try FrozenOccurrenceSelection.freeze(candidates, in: scope)
        guard selected.targets.count == 1, let target = selected.targets.first else { throw CoreTaskFailure.invalidInput }
        // 上下文只提供明确身份；实际业务基线必须来自权威读事务，不使用旧草稿或页面缓存。
        // 定义候选自带的执行数组不是完整性证据；后端必须重新核对该定义的全部执行。
        let lookup: TaskTargetLookup = candidates.contains(where: { if case .definition = $0 { return true }; return false })
            ? .definition(target.reference.task) : .occurrence(target.reference)
        let snapshot = try readTarget(lookup)
        guard snapshot.occurrence.reference == target.reference else { throw CoreTaskFailure.invalidInput }
        return snapshot
    }
}
