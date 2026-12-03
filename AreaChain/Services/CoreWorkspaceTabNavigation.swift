import CoreContracts

extension CoreWorkspaceSession {
    func prepareToClose() -> Bool {
        guard checkCanClose() else { return false }
        finishClosing()
        return true
    }
    func checkCanClose(libraryCloseCommand: CoreCommandSubmission? = nil) -> Bool {
        if pipeline.requiresSettlement { tasks.reportFeedback(pipeline.messageKey); return false }
        if let businessHistory, businessHistory.isBusy { tasks.reportFeedback(businessHistory.messageKey); return false }
        if let issue = bookmarks?.closeIssue { tasks.reportFeedback(issue); return false }
        if tags?.canClose == false { tasks.reportFeedback("core.tags.unsaved"); return false }
        if let collections, !collections.canClose { tasks.reportFeedback(collections.closeIssue); return false }
        if let clipboard, !clipboard.canClose { tasks.reportFeedback("clipboard.retention.uncertain"); return false }
        guard tasks.prepareToClose(durableImageCommand: imageEdits?.durableCommandCloseProof, libraryCloseCommand: libraryCloseCommand,
                                  durablePipelineCommand: pipeline.closeSubmission) else { return false }
        guard records.prepareToClose() else { tasks.reportFeedback(records.messageKey); return false }
        guard resourceWork == nil else { tasks.reportFeedback("resources.processing"); return false }
        if let resourceDelivery, !resourceDelivery.canClose { tasks.reportFeedback("image.delivery.uncertain"); return false }
        if let resources, !resources.prepareToClose() { tasks.reportFeedback(resources.messageKey); return false }
        if let imageEdits, !imageEdits.prepareToClose() { tasks.reportFeedback(imageEdits.messageKey); return false }
        if let ocr, !ocr.prepareToClose() { tasks.reportFeedback(ocr.messageKey); return false }
        if let capture, !capture.prepareToClose() { tasks.reportFeedback(capture.messageKey); return false }
        return true
    }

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
