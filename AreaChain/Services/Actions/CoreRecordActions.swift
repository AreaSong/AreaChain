import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreRecordActionInput {
    var lifecycleCommand: CoreCommandSubmission?
    var fields: [String: String] = [:]
    var target: ObjectRef?
    var snapshot: RecordAggregateSnapshot?
    var protection: RecordProtection = .ordinary
    var listScope: CoreRecordListScope = .records
    var recycled = false
    var generation: UUID?
    var portGeneration: UUID?
    var retainedDraft: CoreRecordRetainedDraftTicket?
}

enum CoreRecordOperation: String, CaseIterable {
    case create = "record.create", edit = "record.edit", open = "record.open"
    case list = "record.list", refresh = "record.refresh", more = "record.more", resolve = "record.resolve", retry = "record.retry"
    case draftSave = "record.draft-save", draftDiscard = "record.draft-discard", draftNew = "record.draft-new"
    case recycle = "record.recycle", restore = "record.restore", inspectRecycled = "record.inspect-recycled"

    var requiresRecycling: Bool { self == .recycle || self == .restore || self == .inspectRecycled }

    var names: [String] {
        switch self {
        case .create: ["create", "创建"]
        case .edit: ["edit", "编辑"]
        case .open: ["open", "打开"]
        case .list: ["list", "列表"]
        case .refresh: ["refresh", "刷新"]
        case .more: ["more", "更多"]
        case .resolve: ["resolve", "核对结果"]
        case .retry: ["retry", "重试"]
        case .draftSave: ["draft-save", "保存草稿"]
        case .draftDiscard: ["draft-discard", "放弃草稿"]
        case .draftNew: ["draft-new", "新建草稿"]
        case .recycle: ["recycle", "回收"]
        case .restore: ["restore", "恢复"]
        case .inspectRecycled: ["inspect-recycled", "检查回收记录"]
        }
    }

    var registration: CommandRegistration {
        var parameters: [CommandParameter] = []
        if self == .create { parameters.append(.init(key: "body", type: .text, positional: true)) }
        if requiresRecycling || [.edit, .open, .resolve, .retry, .draftSave, .draftDiscard].contains(self) {
            parameters.append(.init(key: "target", type: .target, required: true, positional: true))
        }
        if self == .create || self == .edit {
            parameters += [.init(key: "title", type: .text), .init(key: "date", type: .text), .init(key: "private", type: .boolean)]
            if self == .edit { parameters.append(.init(key: "body", type: .text)) }
        }
        if self == .list { parameters += [.init(key: "day", type: .text), .init(key: "recycled", type: .boolean)] }
        if self == .refresh || self == .more {
            parameters.append(.init(key: "scope", type: .choice(CoreRecordListScope.allCases.map(\.rawValue))))
        }
        return .init(contract: .init(id: rawValue, version: self == .list ? 2 : 1), syntax: .init(paths: [["record", names[0]], ["记录", names[1]]],
            parameters: parameters, input: .none, output: .none))
    }
}

@MainActor final class CoreRecordAction: BaseAction, CoreCommandAction {
    let operation: CoreRecordOperation
    private weak var records: CoreRecordSession?
    private let reveal: () -> Void
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreRecordOperation, records: CoreRecordSession, reveal: @escaping () -> Void) {
        self.operation = operation; self.records = records; self.reveal = reveal
        super.init(id: .init(operation.rawValue), titleKey: "records.action." + operation.names[0],
            englishTitle: operation.names[0], chineseTitle: operation.names[1],
            commandNames: ["record " + operation.names[0], "记录 " + operation.names[1]], category: .diary, recordsUndo: false)
    }

    func invoke(_ input: CoreRecordActionInput, source: String = "") -> CoreCommandResult {
        guard let records, !records.recycling.isRetired else { return .init(success: false, messageKey: "core.tasks.failed") }
        if let generation = input.generation {
            guard generation == records.recycling.generation, input.portGeneration == records.documentPortGeneration,
                  input.snapshot.map(records.visibleItems.contains) ?? true else {
                return .init(success: false, messageKey: "records.list.refreshNeeded")
            }
        }
        let success: Bool
        switch operation {
        case .create: success = records.createCommand(fields: input.fields, protection: input.protection, source: source)
        case .edit:
            guard let snapshot = input.snapshot else { return .init(success: false, messageKey: "core.tasks.invalid") }
            success = records.editCommand(snapshot, fields: input.fields, protection: input.protection, source: source)
        case .list:
            success = records.list(input.fields["day"], recycled: input.recycled)
            if success { reveal() }
        case .refresh: success = records.refresh(scope: input.listScope)
        case .more: success = records.loadMore(scope: input.listScope)
        case .draftNew: records.showCreator(); success = true; reveal()
        case .open:
            success = input.target.map { records.open($0, expected: input.snapshot?.metadata.reference) } ?? false
            if success { reveal() }
        case .resolve: success = input.target.map(records.resolve) ?? false
        case .retry: success = input.target.map(records.retry) ?? false
        case .draftSave:
            let command = source.isEmpty ? nil : records.commandBuffer.capture(source)
            if input.target == records.creator.document.baseline.owner.object { success = records.saveCreator(command: command) }
            else if let object = input.target, let draft = records.drafts[object] { success = records.save(draft, command: command) }
            else { success = false }
        case .draftDiscard:
            if let object = input.target, records.recycling.heldDrafts.contains(object), source.isEmpty,
               input.retainedDraft?.matches(records, target: object) != true {
                return .init(success: false, messageKey: "records.list.refreshNeeded")
            }
            if let ticket = input.retainedDraft, !ticket.matches(records, target: input.target) {
                return .init(success: false, messageKey: "records.list.refreshNeeded")
            }
            if input.target == records.creator.document.baseline.owner.object { success = records.discardCreator() }
            else if let object = input.target { success = records.discard(object) }
            else { success = false }
        case .recycle, .restore:
            guard records.recycling.isAvailable, let snapshot = input.snapshot else {
                return .init(success: false, messageKey: "core.tasks.invalid")
            }
            let command = input.lifecycleCommand ?? (source.isEmpty ? nil : records.commandBuffer.capture(source))
            success = records.changeRecycled(snapshot, recycled: operation == .recycle, command: command)
        case .inspectRecycled:
            success = input.snapshot.map(records.inspectRecycled) ?? false
        }
        return .init(success: success, messageKey: records.messageKey)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let records, !records.recycling.isRetired,
              !operation.requiresRecycling || records.recycling.isAvailable else { throw CoreRecordFailure.invalidInput }
        var input = CoreRecordActionInput()
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreRecordFailure.invalidInput }
            switch values[0] {
            case .text(let value): input.fields[key] = value
            case .choice(let value):
                guard key == "scope", let scope = CoreRecordListScope(rawValue: value) else { throw CoreRecordFailure.invalidInput }
                input.listScope = scope
            case .boolean(let value) where key == "recycled": input.recycled = value
            case .boolean(let value): input.protection = value ? .private : .ordinary
            case .target(let word):
                if [.draftSave, .draftDiscard].contains(operation) { input.target = try records.commandDraftTarget(word) }
                else if [.resolve, .retry].contains(operation) { input.target = try records.commandPendingTarget(word) }
                else if operation == .restore || operation == .inspectRecycled {
                    input.snapshot = try records.commandRecycledTarget(word)
                }
                else {
                    let value = try records.commandTarget(word)
                    input.target = value.metadata.reference.object; input.snapshot = value
                }
            default: throw CoreRecordFailure.invalidInput
            }
        }
        let submitted = records.commandBuffer.capture(source)
        let result = invoke(input, source: source)
        if result.success { records.commandBuffer.acknowledge(submitted) }
        return result
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreRecordFailure.invalidInput }
        let bound = try CommandBinder.bind(syntax, registrations: CoreRecordOperation.allCases.map(\.registration))
        guard bound.steps.count == 1, let step = bound.steps.first, step.registration.contract.id == operation.rawValue else {
            throw CoreRecordFailure.invalidInput
        }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreRecordActions(records: CoreRecordSession, reveal: @escaping () -> Void) -> [BaseAction] {
        CoreRecordOperation.allCases.filter { !$0.requiresRecycling || records.recycling.isAvailable }
            .map { CoreRecordAction($0, records: records, reveal: reveal) }
    }
}
