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
                guard let scope = CoreTaskListScope(rawValue: value) else { throw CoreTaskFailure.invalidInput }
                input.listScope = scope
            case .choice(let value) where key == "priority": input.fields[key] = value
            case .boolean(let value) where key == "clear":
                guard value else { throw CoreTaskFailure.invalidReminders }
                input.fields[key] = "true"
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
                    input.target = try documentDraftTarget(word).baseline.occurrence.reference
                    continue
                }
                if [CoreTaskOperation.complete, .schedule, .fixRepeat].contains(where: { $0.rawValue == step.registration.contract.id }),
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

    func documentDraftTarget(_ word: CommandWord) throws -> CoreTaskEditDraft {
        let selection = try CommandTargetResolver.classify(word, in: .init(library: library))
        let matches: [CoreTaskEditDraft]
        switch selection {
        case .current: matches = activeEditDraft.map { [$0] } ?? []
        case .selected: throw CoreTaskFailure.invalidInput
        case .lookup(.occurrence(let ref)): matches = editDrafts[ref].map { [$0] } ?? []
        case .lookup(.definition(let ref)): matches = editDrafts.values.filter { $0.baseline.definition.reference.object == ref }
        case .lookup(.name(let title)): matches = editDrafts.values.filter { $0.title == title || $0.baseline.definition.title == title }
        }
        guard matches.count == 1, let draft = matches.first else { throw CoreTaskFailure.invalidInput }
        return draft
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
