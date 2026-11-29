import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Observation

@MainActor @Observable
final class CoreObjectPreview {
    let object: ObjectDocumentSnapshot
    let document: CoreDocumentEditorSession
    let definition: ObjectRevisionRef?
    let isRecycledRecord: Bool
    init(_ value: LocatedDocumentSnapshot, definition: ObjectRevisionRef? = nil, isRecycledRecord: Bool = false) {
        object = value.object; document = CoreDocumentEditorSession(value.object.document)
        self.definition = definition
        self.isRecycledRecord = isRecycledRecord
        document.location = value.location.position
    }
}

/// 组合宿主提供的内容会话、统一动作和工作台导航。
@MainActor @Observable
final class CoreWorkspaceSession {
    let tasks: CoreTaskSession
    var collections: CoreCollectionsSession?
    var tags: CoreTagsSession?
    var bookmarks: CoreBookmarkSession?
    let records: CoreRecordSession
    let resources: CoreResourceSession?
    let ocr: CoreOCRSession?
    let imageEdits: CoreImageEditSession?
    let clipboard: CoreClipboardSession?
    let resourceDelivery: CoreResourceDeliverySession?
    let tableImport = CoreDocumentTableImport()
    let imageViewer = CoreResourceImageSession()
    let pipeline = CoreCommandPipeline()
    var businessHistory: CoreBusinessHistorySession?
    var imageNavigationWork: Task<Void, Never>?
    let capture: CoreCaptureWorkspace?
    var platformCaptureControls: CoreCaptureWorkspace? { capture?.hasPlatformDirectory == true ? capture : nil }
    let resourceSourceReader: CoreResourceSourceReader?
    var resourcePreview: CoreResourcePresentation?
    var resourceWork: Task<Void, Never>?
    var resourcePreviewWork: Task<Void, Never>?
    private var resourcePreviewGeneration = UUID()
    var previewIntentID: UUID { resourcePreviewGeneration }
    private(set) var objects: any DocumentObjectPersistencePort
    let navigation: WorkspaceNavigation
    var referencePicker: CoreReferencePickerState?
    var preview: CoreObjectPreview?
    private(set) var metadataPreview: ContentSearchHit?
    var hasPreview: Bool { preview != nil || metadataPreview != nil || resourcePreview != nil }
    private var previewFromSearch = false
    var previewSearchQuery: ContentSearchQuery? {
        definitionSearchReturn?.query ?? (previewFromSearch || canReturnFromTagSearch ? search?.query : nil)
    }
    var savedDefinitionSearchReturn: CoreTaskSearchReturn?
    var resourcePreviewSearchSource: CoreSearchSource? { previewFromSearch ? search?.source : nil }
    private(set) var search: CoreSearchSession?
    private(set) var searchLocaleIdentifier = Locale.current.identifier
    @ObservationIgnored private var restoringSearchInput = false
    var showsCommandHelp = false
    private var previewReturnTab: WorkspaceTab?
    private(set) var backlinks: [RelationRef] = []
    private var referenceTitles: [ObjectRef: String] = [:]
    var registry: ActionRegistry { tasks.registry }
    var library: LibraryID { tasks.library }
    var messageKey: String { tasks.messageKey }

    init(tasks: CoreTaskSession, records: CoreRecordSession, objects: any DocumentObjectPersistencePort,
         navigation: WorkspaceNavigation, searchPort: (any ContentSearchPort)? = nil,
         resources: CoreResourceSession? = nil, resourceSourceReader: CoreResourceSourceReader? = nil, ocr: CoreOCRSession? = nil, capture: CoreCaptureWorkspace? = nil, imageEdits: CoreImageEditSession? = nil,
         resourceDelivery: CoreResourceDeliverySession? = nil, clipboard: CoreClipboardSession? = nil) {
        self.tasks = tasks; self.records = records; self.objects = objects; self.navigation = navigation
        self.resources = resources; self.resourceSourceReader = resourceSourceReader; self.ocr = ocr; self.capture = capture; self.imageEdits = imageEdits
        self.clipboard = clipboard
        self.resourceDelivery = resourceDelivery
        if let clipboard {
            registry.register(StandardActionCatalog.coreClipboardActions(workspace: self))
            clipboard.onFeedback = { [weak tasks] in tasks?.reportFeedback($0) }
            clipboard.onPublished = { [weak resources] _ in _ = resources?.refresh() }
            clipboard.records?.onPublished = { [weak records] _ in _ = records?.refresh() }
        }
        if let resourceDelivery {
            registry.register(StandardActionCatalog.coreResourceDeliveryActions(workspace: self))
            resourceDelivery.onFeedback = { [weak tasks] in tasks?.reportFeedback($0) }
        }
        registry.register(StandardActionCatalog.coreRecordActions(records: records, reveal: { [weak self] in
            self?.dismissPreview(); self?.navigation.selectedTab = .diary
        }))
        records.onInspectRecycled = { [weak self] in self?.presentRecycledRecord($0) }
        records.onLifecycleRead = { [weak self] object, active in
            if let self, let preview, preview.object.owner.object == object, preview.isRecycledRecord == active { dismissPreview() }
        }
        registry.register(StandardActionCatalog.coreDocumentActions(workspace: self))
        registry.register(StandardActionCatalog.coreObjectActions(workspace: self))
        registry.register(StandardActionCatalog.coreSearchActions(workspace: self))
        installBusinessHistory(objects as? any BusinessHistoryPersistencePort)
        registry.register(StandardActionCatalog.coreBusinessHistoryActions(workspace: self))
        if resources != nil {
            registry.register(StandardActionCatalog.coreResourceActions(workspace: self))
            registry.register(StandardActionCatalog.coreResourceImageViewActions(workspace: self))
        }
        if let imageEdits {
            registry.register(StandardActionCatalog.coreImageEditActions(workspace: self))
            imageEdits.onFeedback = { [weak tasks] in tasks?.reportFeedback($0) }
            imageEdits.hasConflictingResourceDraft = { [weak resources] in resources?.isDirty($0) == true }
            imageEdits.captureCleanResourceDraft = { [weak resources] in resources?.cleanDraftStamp($0) }
            imageEdits.onSaved = { [weak resources] _, _, stamp in
                guard let resources else { return false }
                let synchronized = stamp.map(resources.synchronizeCleanDraft) ?? true
                return resources.refresh() && synchronized
            }
            imageEdits.onRevealDraft = { [weak self] draft in
                self?.startResourcePreview(.fixed(draft.source), imageDraft: draft.id)
            }
        }
        if let capture {
            registry.register(StandardActionCatalog.coreCaptureActions(workspace: self))
            capture.onFeedback = { [weak tasks] in tasks?.reportFeedback($0) }
            capture.onPublished = { [weak self] value, intent in
                guard let self else { return }
                _ = self.resources?.refresh()
                if let intent, self.previewIntentID == intent { self.startResourcePreview(.fixed(value.content.reference)) }
            }
        }
        if let ocr {
            registry.register(StandardActionCatalog.coreOCRActions(workspace: self))
            registry.register(StandardActionCatalog.coreOCROutputActions(workspace: self))
            ocr.onReveal = { [weak self] input in
                guard let self else { return }
                let origin = self.resourcePreview?.reference.object == input.source.object ? self.resourcePreviewSearchSource : nil
                self.startResourcePreview(.fixed(input.source), page: input.page, searchSource: origin)
            }
            ocr.outputs?.onTaskSaved = { [weak tasks] in tasks?.synchronizeCleanDraft($0) }
            ocr.outputs?.onRecordSaved = { [weak records] in try records?.synchronizeCleanDraft($0) }
            ocr.outputs?.onTaskDescriptionSaved = { [weak tasks] in try tasks?.synchronizeSharedContent($0) }
            ocr.outputs?.allowsTaskContentWrite = { [weak tasks] object in
                guard let tasks, tasks.documentEditingAvailable else { return false }
                return !tasks.definitions.hasDirtyDraft(object) && !tasks.hasPendingSharedContent(for: object)
            }
        }
        installTags(objects as? any TagPersistencePort)
        if let searchPort {
            installSearch(searchPort)
            pipeline.install(objects as? any PipelineRunPersistencePort, library: library)
            registry.register(StandardActionCatalog.corePipelineControls(workspace: self))
        }
        installReconnectGuards()
        tasks.revealTasks = { [weak self] in
            self?.dismissPreview(); self?.navigation.selectedTab = .allItems
        }
        tasks.commandRouter = { [weak self] source in self?.submit(source) ?? false }
    }
    private func installSearch(_ port: any ContentSearchPort) {
        let search = CoreSearchSession(port: port, objects: objects, library: library)
        self.search = search
        search.onOpen = { [weak self] opened, incoming in try self?.presentSearch(opened, incoming: incoming) }
        tasks.commandBuffer.onChange = { [weak self] text in
            self?.searchInputChanged(text); self?.imageEdits?.captureCommandInput()
        }
    }

    @discardableResult func invokeSearch(_ operation: CoreSearchOperation, input: CoreSearchActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.rawValue)) as? CoreSearchAction else { return false }
        let result = action.invoke(input)
        tasks.reportFeedback(result.messageKey)
        return result.success
    }

    func restoreSearchInput(_ text: String) {
        restoringSearchInput = true
        defer { restoringSearchInput = false }
        tasks.commandBuffer.text = text
    }

    func updateSearchLocale(_ identifier: String) {
        guard !searchLocaleIdentifier.utf8.elementsEqual(identifier.utf8) else { return }
        searchLocaleIdentifier = identifier
        searchInputChanged(tasks.commandDraft)
    }

    private func searchInputChanged(_ text: String) {
        guard !restoringSearchInput, let search else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            search.clear()
            if previewFromSearch { dismissPreview() }
            let pending = tasks.hasPendingWrite || records.hasPendingRequests || resources?.hasPendingRequests == true ||
                bookmarks?.pendingRequests.isEmpty == false
            tasks.reportFeedback(pending ? "core.tasks.uncertain" : "core.tasks.ready")
        } else if case .search = try? CommandParser.parse(text) {
            invokeSearch(.query, input: .init(text: text, immediately: false))
        } else {
            search.enterCommand()
        }
    }
    func replaceSearchPort(_ port: any ContentSearchPort) {
        savedDefinitionSearchReturn = nil
        search?.replace(port: port, objects: objects, library: library)
    }
    private func presentSearch(_ opened: ContentSearchOpened, incoming: [RelationRef]) throws {
        try LibraryScope(library: library).validate(opened.hit.object.object)
        if try presentCollectionSearch(opened) { return }
        if try presentBookmarkSearch(opened) { return }
        if try presentTagSearch(opened) { return }
        if !hasPreview { previewReturnTab = navigation.selectedTab }
        if opened.hit.kind == .resource {
            guard opened.location == nil, opened.hit.documentVersion == nil,
                  let version = opened.hit.resourceVersion else { throw CoreContentFailure.invalidTarget }
            startResourcePreview(.fixed(version), searchSource: search?.source, searchHit: opened.hit)
            return
        }
        invalidateResourcePreview()
        if let located = opened.location {
            guard located.object.owner.object == opened.hit.object.object else { throw CoreContentFailure.invalidTarget }
            let definition = try editableDefinition(for: located, expected: opened.hit.object)
            preview = CoreObjectPreview(located, definition: definition); metadataPreview = nil
        } else {
            guard opened.hit.kind == .task, opened.hit.documentVersion == nil else { throw CoreContentFailure.invalidTarget }
            preview = nil; metadataPreview = opened.hit
        }
        previewFromSearch = true; backlinks = incoming
        navigation.selectedTab = opened.hit.kind == .record ? .diary : .allItems
        tasks.reportFeedback(opened.location == nil ? "content.search.noBody" : "content.location.opened")
    }

    func replaceObjectPort(_ port: any DocumentObjectPersistencePort) {
        tableImport.cancel(); objects = port
        installBusinessHistory(port as? any BusinessHistoryPersistencePort)
        installTags(port as? any TagPersistencePort)
        if search != nil { pipeline.install(port as? any PipelineRunPersistencePort, library: library) }
        if let port = port as? any BookmarkPersistencePort { bookmarks?.replacePort(port) }
    }
    func draftEditor(_ word: CommandWord, owner: String) throws -> CoreDocumentEditorSession {
        if owner == "task" { return try tasks.documentDraftTarget(word).document }
        guard owner == "record" else { throw CoreContentFailure.invalidTarget }
        let object = try records.commandDraftTarget(word)
        guard tasks.documentEditingAvailable, !records.recycling.heldDrafts.contains(object) else { throw CoreContentFailure.invalidTarget }
        if object == records.creator.document.baseline.owner.object { return records.creator.document }
        guard let draft = records.drafts[object] else { throw CoreContentFailure.invalidTarget }
        return draft.document
    }

    @discardableResult func applyDocument(_ operation: CoreDocumentOperation, editor: CoreDocumentEditorSession) -> Bool {
        guard let action = registry.action(for: .init(CoreDocumentActionKind.kind(operation).rawValue)) as? CoreDocumentAction else { return false }
        let result = action.invokeDraft(operation, editor: editor)
        tasks.reportFeedback(result.messageKey)
        return result.success
    }

    func cachedReferenceDisplayTitle(_ object: ObjectRef) -> String? { referenceTitles[object] }
    func referenceDisplayTitle(_ object: ObjectRef, refresh: Bool = false) -> String? {
        if !refresh, let title = referenceTitles[object] { return title }
        do {
            try LibraryScope(library: library).validate(object)
            if let resource = try? resources?.readTarget(.reference(object)) {
                referenceTitles[object] = resource.metadata.name; return resource.metadata.name
            }
            if let value = try? currentBookmark(object) { referenceTitles[object] = value.displayTitle; return value.displayTitle }
            guard let value = try objects.readObjectDocument(object) else { return nil }
            if let title = value.title { referenceTitles[object] = title; return title }
            for block in value.document.blocks {
                if let text = try? value.document.text(at: .init(owner: object, position: .block(block.id))),
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return String(text.prefix(80))
                }
            }
            return nil
        } catch { return nil }
    }

    func chooseReference(_ object: ObjectRef, fixed: Bool, expected: ContentVersionRef? = nil, ticket: CoreReferencePickerTicket? = nil) {
        guard ticket?.matches(self) ?? true, let picker = referencePicker, let editor = editor(picker.editorID) else { return }
        if let context = picker.tableImport { chooseTableCSV(object, editor: editor, context: context); return }
        do {
            let target: ContentReference
            if let resource = try? resources?.readTarget(.reference(object)) {
                target = fixed ? .fixed(resource.content.reference) : .current(object)
                referenceTitles[object] = resource.metadata.name
            } else if let value = try? currentBookmark(object) {
                target = try bookmarkReference(object, fixed: fixed)
                referenceTitles[object] = value.displayTitle
            } else {
                guard let value = try objects.readObjectDocument(object) else { throw DocumentObjectReadError.missingObject }
                if fixed, let expected, value.document.version != expected { throw DocumentObjectReadError.versionUnavailable }
                target = fixed ? .fixed(value.document.version) : .current(object)
                referenceTitles[object] = value.title ?? "↗"
            }
            guard ticket?.matches(self) ?? true else { return }
            let applied: Bool
            if let block = picker.replacing { applied = applyDocument(.replaceReference(block, target), editor: editor) }
            else { applied = applyDocument(.insertReference(target, before: nil), editor: editor) }
            if applied { referencePicker = nil }
        } catch { tasks.reportFeedback("content.reference.unavailable") }
    }

    @discardableResult func open(_ target: ContentReference, position: BodyLocation.Position, command: CoreCommandSubmission? = nil) -> Bool {
        do {
            try LibraryScope(library: library).validate(target.object)
            search?.enterCommand()
            if (try? resources?.readTarget(.reference(target.object))) != nil {
                guard position == .object else { throw ResourceValidation.invalidLocation }
                let source = resourcePreview?.reference.object == target.object ? resourcePreviewSearchSource : nil
                startResourcePreview(target, command: command, searchSource: source); return false
            }
            if let value = try bookmarks?.bookmarkIfPresent(target.object) {
                try presentBookmark(value, for: target, position: position, command: command); return true
            }
            let value = try objects.readLocation(target, position: position)
            cancelImageViewing()
            resourcePreviewGeneration = UUID(); resourcePreviewWork?.cancel(); resourcePreviewWork = nil; resourcePreview = nil
            let incoming = try objects.readBacklinks(to: target.object)
            if !hasPreview { previewReturnTab = navigation.selectedTab }
            metadataPreview = nil; previewFromSearch = false
            let definition: ObjectRevisionRef?
            if case .current = target { definition = try editableDefinition(for: value) } else { definition = nil }
            preview = CoreObjectPreview(value, definition: definition)
            backlinks = incoming
            referenceTitles[target.object] = value.object.title ?? "↗"
            navigation.selectedTab = value.object.owner.kind == .record ? .diary : .allItems
            tasks.reportFeedback("content.location.opened"); return true
        } catch { tasks.reportFeedback("content.reference.unavailable"); return false }
    }

    private func presentRecycledRecord(_ value: RecordAggregateSnapshot) {
        guard tasks.documentEditingAvailable, records.recycling.mode == .recycled else { return }
        search?.enterCommand(); dismissPreview()
        let document = value.document, object = value.metadata.reference.object
        let projection = ObjectDocumentSnapshot(owner: document.owner, title: value.metadata.title, document: document)
        preview = CoreObjectPreview(.init(object: projection, location: .init(owner: object, position: .object)), isRecycledRecord: true)
        previewReturnTab = .diary
        navigation.selectedTab = .diary
    }

    func invokePreviewClose() {
        guard let action = registry.action(for: .init(CoreObjectOperation.close.rawValue)) as? CoreObjectAction else { return }
        let result = action.invokeClose()
        tasks.reportFeedback(result.messageKey)
    }

    func dismissPreview() {
        imageEdits?.closeEditor()
        ocr?.invalidateReadIntent()
        invalidateResourcePreview()
        preview = nil; metadataPreview = nil; previewFromSearch = false; backlinks = []
        if let previewReturnTab { navigation.selectedTab = previewReturnTab }
        previewReturnTab = nil
    }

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

    private func invalidateResourcePreview() {
        cancelImageViewing()
        resourcePreviewGeneration = UUID(); resourcePreviewWork?.cancel(); resourcePreviewWork = nil; resourcePreview = nil
    }
    func revealResources() { dismissPreview(); navigation.selectedTab = .attachments }

    @discardableResult func invokeResource(_ operation: CoreResourceOperation, input: CoreResourceActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.rawValue)) as? CoreResourceAction else { return false }
        let result = action.invoke(input); tasks.reportFeedback(result.messageKey); return result.success
    }

    @discardableResult func revealOCRRead(job: OCRJobRef, previewIntent: UUID, operation: UUID) -> Bool {
        guard previewIntentID == previewIntent, let ocr, !ocr.isRetired, ocr.selected == job,
              ocr.completedReadOperation == operation, let input = ocr.activeJob?.definition.pages.first else { return false }
        startResourcePreview(.fixed(input.source), page: input.page)
        return true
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
            let object = try resources.readTarget(.name(name)).metadata.reference.object
            if draft, resources.drafts[object] == nil { throw CoreResourceFailure.invalidInput }
            return object
        default: throw CoreResourceFailure.invalidInput
        }
    }

    func startResourcePreview(_ reference: ContentReference, page: Int = 1,
                              command: CoreCommandSubmission? = nil, searchSource: CoreSearchSource? = nil,
                              searchHit: ContentSearchHit? = nil, imageDraft: UUID? = nil,
                              imageGallery: CoreResourceImageGallery? = nil, viewingOnly: Bool = false) {
        guard let resources else { tasks.reportFeedback("resources.unavailable"); return }
        if let searchSource {
            guard search?.accepts(searchSource) == true else { return }
        } else { search?.enterCommand() }
        if let imageDraft {
            guard let draft = imageEdits?.activeDraft, draft.id == imageDraft, reference == .fixed(draft.source) else { return }
        } else if !viewingOnly { imageEdits?.closeEditor() }
        let gallery = imageGallery ?? makeImageGallery(searchSource: searchSource)
        cancelImageViewing()
        let job = UUID(); resourcePreviewGeneration = job
        if !hasPreview { previewReturnTab = navigation.selectedTab }
        preview = nil; metadataPreview = nil; backlinks = []
        previewFromSearch = searchSource != nil
        resourcePreview = .init(reference: reference, page: page)
        navigation.selectedTab = .attachments
        tasks.reportFeedback("resources.processing")
        resourcePreviewWork?.cancel()
        resourcePreviewWork = Task { [weak self] in
            do {
                let read = try await resources.openContent(reference)
                if let searchHit, read.snapshot.metadata.reference != searchHit.object || read.snapshot.content.reference != searchHit.resourceVersion {
                    throw ContentSearchError.staleHit
                }
                let visual = try await Task.detached(priority: .userInitiated) { try CoreResourcePreviewDecoder().decode(read, page: page) }.value
                guard let self, self.resourcePreviewGeneration == job else { return }
                guard searchSource == nil || self.search?.source == searchSource else { self.dismissPreview(); return }
                self.resourcePreview = .init(reference: reference, page: page, read: read, visual: visual)
                if read.content.mediaType.hasPrefix("image/"), let presentation = self.resourcePreview {
                    self.imageViewer.attach(read, previewID: presentation.id,
                        gallery: gallery.resolving(reference, displayed: read.content.reference), resources: resources)
                }
                self.backlinks = try self.objects.readBacklinks(to: reference.object)
                self.referenceTitles[reference.object] = read.snapshot.metadata.name
                self.tasks.reportFeedback("content.location.opened")
                if let command {
                    if searchSource != nil, let query = self.previewSearchQuery, resources.commandBuffer.matches(command) {
                        self.restoreSearchInput(query.text)
                    } else { resources.commandBuffer.acknowledge(command) }
                }
                self.resourcePreviewWork = nil
            } catch {
                guard let self, self.resourcePreviewGeneration == job else { return }
                self.resourcePreview = .init(reference: reference, page: page, errorKey: CoreResourcePresentation.errorKey(error))
                self.tasks.reportFeedback(CoreResourcePresentation.errorKey(error)); self.resourcePreviewWork = nil
            }
        }
    }

}
