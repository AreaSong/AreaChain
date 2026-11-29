import CoreContracts
import Domain
import Foundation

package enum OCRPreparation {
    package static func validate(definition: OCRJobDefinition, pages: [OCRPageSnapshot], stopped: Bool, bindings: [OCRTargetBinding]) throws {
        guard definition.pages.count == pages.count, zip(definition.pages, pages).allSatisfy({ $0 == $1.input }) else {
            throw OCRValidation.invalidResult
        }
        var sawIncomplete = false, attempts = Set<UUID>()
        for page in pages {
            guard page.attempts.allSatisfy({ $0.configuration == definition.configuration }) else { throw OCRValidation.invalidResult }
            for result in page.attempts { guard attempts.insert(result.attempt).inserted else { throw OCRValidation.duplicateAttempt } }
            if sawIncomplete, !page.attempts.isEmpty { throw OCRValidation.outOfOrder }
            if page.result?.isSuccess != true { sawIncomplete = true }
        }
        if stopped {
            guard pages.first(where: { $0.result?.isSuccess != true })?.result?.isSuccess == false else { throw OCRValidation.invalidResult }
        }
        guard Set(bindings.map { $0.request.reference }).count == bindings.count else { throw OCRValidation.invalidTarget }
        for binding in bindings {
            let target = binding.request
            guard !sawIncomplete, target.reference.library == definition.reference.library else { throw OCRValidation.invalidTarget }
            switch target {
            case .task(let request):
                guard request.mutation.acceptsOCRTargetBinding else { throw OCRValidation.invalidTarget }
                guard request.mutation.target.task.library == definition.reference.library else { throw OCRValidation.invalidTarget }
            case .record(let request):
                guard request.mutation.acceptsOCRTargetBinding, request.mutation.target.library == definition.reference.library else {
                    throw OCRValidation.invalidTarget
                }
            case .taskDescription(let append):
                guard append.target.library == definition.reference.library else { throw OCRValidation.invalidTarget }
            }
        }
    }
    package static func apply(_ mutation: LocalOCRMutation, current: OCRJobSnapshot?) throws -> (snapshot: OCRJobSnapshot, changed: Bool) {
        switch mutation {
        case .create(let definition, let revision):
            guard current == nil else { throw TaskPersistenceError.duplicateIdentity }
            let pages = try definition.pages.map { try OCRPageSnapshot(input: $0, attempts: []) }
            return try (.init(definition: definition, revision: revision, pages: pages), true)
        case .edit(let change):
            guard let current else { throw OCRValidation.missingJob }
            guard current.definition.reference == change.reference, current.revision == change.expectedRevision else { throw OCRValidation.staleRevision }
            var pages = current.pages, stopped = current.isStopped, bindings = current.bindings
            switch change.edit {
            case .recordPage(let ordinal, let result):
                guard !stopped else { throw OCRValidation.stopped }
                guard ordinal == current.nextOrdinal, pages.indices.contains(ordinal) else { throw OCRValidation.outOfOrder }
                guard result.input == pages[ordinal].input, result.configuration == current.definition.configuration else { throw OCRValidation.invalidResult }
                guard !pages.flatMap(\.attempts).contains(where: { $0.attempt == result.attempt }) else { throw OCRValidation.duplicateAttempt }
                pages[ordinal] = try .init(input: result.input, attempts: pages[ordinal].attempts + [result]); stopped = !result.isSuccess
            case .revisePage(let ordinal, let text):
                guard pages.indices.contains(ordinal), pages[ordinal].result?.isSuccess == true else { throw OCRValidation.invalidTarget }
                if pages[ordinal].text?.utf8.elementsEqual(text.utf8) == true { return (current, false) }
                pages[ordinal] = try .init(input: pages[ordinal].input, attempts: pages[ordinal].attempts, editedText: text)
            case .resume:
                guard stopped else { return (current, false) }; stopped = false
            case .bindTarget(let value):
                guard current.isComplete else { throw OCRValidation.invalidTarget }
                if let old = bindings.first(where: { $0.request.reference == value.reference }) {
                    guard old.request == value else { throw OCRValidation.invalidTarget }; return (current, false)
                }
                if case .taskDescription(let append) = value { try append.validate(against: current) }
                bindings.append(.init(sourceRevision: current.revision, request: value))
            }
            guard change.newRevision != current.revision else { throw DomainValidation.unchangedRevision }
            return try (.init(definition: current.definition, revision: change.newRevision, pages: pages, isStopped: stopped, bindings: bindings), true)
        }
    }
}

extension LocalTaskMutation {
    /// 维护可作为 OCR 目标的原任务请求范围。历史恢复只由业务历史事务提交。
    public var acceptsOCRTargetBinding: Bool {
        switch self {
        case .create, .edit: true
        case .state(let edit): edit.recurrenceTarget == nil && (edit.command == .complete || edit.command == .reopen)
        case .timing, .stateHistory, .descriptionHistory, .priority, .priorityHistory, .reminders, .remindersHistory, .scheduleHistory: false
        }
    }
}

extension LocalOCRMutation {
    package var job: OCRJobRef {
        switch self {
        case .create(let definition, _): definition.reference
        case .edit(let value): value.reference
        }
    }
}
extension OCRTargetRequest {
    public var reference: CommitRequestRef {
        switch self {
        case .task(let request): request.reference
        case .record(let request): request.reference
        case .taskDescription(let append): append.reference
        }
    }
}
