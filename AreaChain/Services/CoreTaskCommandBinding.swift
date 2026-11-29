import ApplicationCore
import CoreContracts
import Domain

extension CoreTaskSession {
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
            case .target(let word):
                if key == "series", case .lookup(let lookup) = try CommandTargetResolver.classify(word, in: .init(library: library)) {
                    input.recurrenceLookup = lookup
                    continue
                }
                if key == "parent" {
                    input.parent = try target(word, context: frozen).definition.reference.object
                    continue
                }
                guard key == "target" else { throw CoreTaskFailure.invalidInput }
                if [CoreTaskOperation.draftSave.rawValue, CoreTaskOperation.draftDiscard.rawValue].contains(step.registration.contract.id) {
                    if step.registration.contract.id == CoreTaskOperation.draftDiscard.rawValue,
                       step.parameters["scope"] == [.choice("reminders")] {
                        input.reminderDiscard = try reminderDiscardTarget(word)
                        continue
                    }
                    let draft = try documentDraftTarget(word)
                    if draft.baseline.definition.kind == .repeating || definitionEditing == draft.object {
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
                if let operation = CoreTaskOperation(rawValue: step.registration.contract.id),
                   operation.occurrenceCommand != nil || [.schedule, .fixRepeat, .reminders].contains(operation),
                   case .lookup(.occurrence(let reference)) = try CommandTargetResolver.classify(word, in: .init(library: library)),
                   let selection = recurrence.selection(reference) {
                    input.target = reference
                    input.recurrenceTarget = selection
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
        case .lookup(.definition(let ref)): matches = editableSharedDrafts[ref].map { [$0] } ?? []
        case .lookup(.name(let title)):
            matches = editableSharedDrafts.values.filter { $0.title == title || $0.baseline.definition.title == title }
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
        case .current: candidates = context.current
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
