import ApplicationCore
import CoreContracts

extension CoreWorkspaceSession {
    @discardableResult func invokeResource(_ operation: CoreResourceOperation, input: CoreResourceActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.rawValue)) as? CoreResourceAction else { return false }
        let result = action.invoke(input); tasks.reportFeedback(result.messageKey); return result.success
    }

    @discardableResult func invokeImageEdit(_ operation: CoreImageEditOperation, input: CoreImageEditActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.rawValue)) as? CoreImageEditAction else { return false }
        let result = action.invoke(input); tasks.reportFeedback(result.messageKey); return result.success
    }

    @discardableResult func invokeCapture(_ operation: CoreCaptureOperation, input: CoreCaptureActionInput = .init()) -> Bool {
        guard capture?.isRetired == false, let action = registry.action(for: .init(operation.rawValue)) as? CoreCaptureAction else { return false }
        let result = action.invoke(input)
        tasks.reportFeedback(result.messageKey)
        return result.success
    }

    @discardableResult func invokeOCR(_ operation: CoreOCROperation, input: CoreOCRActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.rawValue)) as? CoreOCRAction else { return false }
        let result = action.invoke(input); tasks.reportFeedback(result.messageKey)
        return result.success
    }

    @discardableResult func invokeOCROutput(_ operation: CoreOCROutputOperation, input: CoreOCROutputInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.rawValue)) as? CoreOCROutputAction else { return false }
        let result = action.invoke(input); tasks.reportFeedback(result.messageKey); return result.success
    }

    func resourceTarget(_ word: CommandWord, pending: Bool = false, draft: Bool = false) throws -> ObjectRef? {
        guard let resources else { throw CoreResourceFailure.invalidInput }
        let selection = try CommandTargetResolver.classify(word, in: .init(library: library))
        switch selection {
        case .current:
            if pending {
                if let object = resources.editing, resources.pendingRequest(object) != nil { return object }
                guard resources.pendingReferences.count == 1 else { throw CoreResourceFailure.invalidInput }; return resources.pendingReferences[0]
            }
            if draft { return resources.editing }
            guard let object = resources.editing else { throw CoreResourceFailure.invalidInput }; return object
        case .lookup(.definition(let object)):
            if pending { guard resources.pendingRequest(object) != nil else { throw CoreResourceFailure.invalidInput } }
            else if draft { guard resources.drafts[object] != nil else { throw CoreResourceFailure.invalidInput } }
            else { _ = try resources.readTarget(.reference(object)) }
            return object
        case .lookup(.name(let name)):
            if pending {
                let matches = resources.pendingReferences.filter { resources.pendingMetadata($0)?.name == name }
                guard matches.count == 1 else { throw CoreResourceFailure.invalidInput }; return matches[0]
            }
            if draft {
                let matches = resources.drafts.filter { $0.value.name == name || $0.value.baseline.metadata.name == name }
                guard matches.count == 1 else { throw CoreResourceFailure.invalidInput }
                return matches.first?.key
            }
            return try resources.readTarget(.name(name)).metadata.reference.object
        default: throw CoreResourceFailure.invalidInput
        }
    }

}
