import CoreContracts

extension CoreWorkspaceSession {
    var visibleTabEditorOwner: ObjectRef? {
        if showsPlanLocation(.tab(.allItems)) { return tasks.activeSharedDraft?.object }
        if showsPlanLocation(.tab(.diary)), records.recycling.mode == .active {
            return records.activeDraft?.document.baseline.owner.object
        }
        return nil
    }

    func retirePagePresentationForNavigation() -> String? {
        guard referencePicker == nil else { return "nav.tab.picker" }
        guard let close = registry.action(for: .init(CoreObjectOperation.close.rawValue)) as? CoreObjectAction else { return "nav.tab.stale" }
        if let error = close.closeForTabNavigation() { return error }
        search?.enterCommand()
        if let smart = collections?.smartSearch?.session, smart.isOpening { smart.enterCommand() }
        return nil
    }

    func pendingOutputOnPage(_ object: ObjectRef) -> String? {
        if resourceDelivery?.hasUnsettledDelivery(from: object) == true { return "image.delivery.uncertain" }
        guard resourcePreview?.reference.object == object else { return nil }
        if resources?.pendingRequest(object) != nil { return "core.tasks.uncertain" }
        if let images = imageEdits {
            if images.pendingOutputs.contains(where: { $0.source.object == object }) { return "image.edit.uncertain" }
            if images.activeDraft?.source.object == object, [.preparing, .publishing, .recovering].contains(images.phase) {
                return "image.edit.processing"
            }
        }
        if let ocr, ocr.hasUnsettledOutput(from: object) { return "ocr.output.uncertain" }
        return nil
    }
}

extension CoreOCRSession {
    fileprivate func hasUnsettledOutput(from object: ObjectRef) -> Bool {
        jobs.values.contains { job in
            let reference = job.definition.reference
            guard job.definition.pages.contains(where: { $0.source.object == object }) else { return false }
            return pending[reference] != nil || (phase == .committing && (workingJob ?? selected) == reference) ||
                outputs?.settled(job.bindings) == false
        }
    }
}
