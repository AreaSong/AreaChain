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
    let isRecycledTask: Bool
    let isFixed: Bool
    init(_ value: LocatedDocumentSnapshot, definition: ObjectRevisionRef? = nil, isRecycledRecord: Bool = false, isRecycledTask: Bool = false, isFixed: Bool = false) {
        object = value.object; document = CoreDocumentEditorSession(value.object.document)
        self.definition = definition
        self.isRecycledRecord = isRecycledRecord
        self.isRecycledTask = isRecycledTask
        self.isFixed = isFixed
        document.location = value.location.position
    }
}

/// 组合宿主提供的内容会话、统一动作和工作台导航。
@MainActor @Observable
final class CoreWorkspaceSession {
    let tasks: CoreTaskSession
    var collections: CoreCollectionsSession? { didSet { invalidatePageHelpIfChanged(oldValue == nil, collections == nil) } }
    var trash: CoreTrashSession?
    var tags: CoreTagsSession? { didSet { invalidatePageHelpIfChanged(oldValue == nil, tags == nil) } }
    var bookmarks: CoreBookmarkSession? { didSet { invalidatePageHelpIfChanged(oldValue == nil, bookmarks == nil) } }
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
    var resourcePreview: CoreResourcePresentation? { didSet { if oldValue?.id != resourcePreview?.id { navigation.pageHelp.invalidate() } } }
    var resourceWork: Task<Void, Never>?
    var resourcePreviewWork: Task<Void, Never>?
    private var resourcePreviewGeneration = UUID()
    var previewIntentID: UUID { resourcePreviewGeneration }
    private(set) var objects: any DocumentObjectPersistencePort
    let navigation: WorkspaceNavigation
    var referencePicker: CoreReferencePickerState?
    var preview: CoreObjectPreview? { didSet { if oldValue !== preview { navigation.pageHelp.invalidate() } } }
    private(set) var metadataPreview: ContentSearchHit? { didSet { if oldValue != metadataPreview { navigation.pageHelp.invalidate() } } }
    private var previewFromSearch = false
    var previewSearchQuery: ContentSearchQuery? {
        representsOrdinaryPreviewSearch ? definitionSearchReturn?.query ?? (previewFromSearch || canReturnFromTagSearch ? search?.query : nil) : nil
    }
    var savedDefinitionSearchReturn: CoreTaskSearchReturn?
    private(set) var search: CoreSearchSession?
    private(set) var searchLocaleIdentifier = Locale.current.identifier
    @ObservationIgnored private var restoringSearchInput = false
    var showsCommandHelp = false
    var previewReturnTab: WorkspaceTab?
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
            clipboard.onPublished = { [weak resources] _ in _ = resources?.refreshAfterPublication() }
            clipboard.records?.onPublished = { [weak records] _ in _ = records?.refreshAfterPublication() }
        }
        if let resourceDelivery {
            registry.register(StandardActionCatalog.coreResourceDeliveryActions(workspace: self))
            resourceDelivery.onFeedback = { [weak tasks] in tasks?.reportFeedback($0) }
        }
        registry.register(StandardActionCatalog.coreRecordActions(records: records, reveal: { [weak self] in
            self?.revealRecordFromWorkspace()
        }))
        installDocumentLifecycleObservation()
        registry.register(StandardActionCatalog.coreDocumentActions(workspace: self))
        registry.register(StandardActionCatalog.coreObjectActions(workspace: self))
        registry.register(StandardActionCatalog.coreSearchActions(workspace: self))
        registry.register(StandardActionCatalog.corePageHelpActions(workspace: self))
        installCalendar()
        installBusinessHistory(objects as? any BusinessHistoryPersistencePort)
        registry.register(StandardActionCatalog.coreBusinessHistoryActions(workspace: self))
        if resources != nil {
            registry.register(StandardActionCatalog.coreResourceActions(workspace: self))
            installResourceLifecycleObservation()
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
                return resources.refreshAfterPublication() && synchronized
            }
            imageEdits.onRevealDraft = { [weak self] draft in
                guard let self else { return }
                if (try? resources?.requireActive(.init(draft.baseline.metadata))) != nil {
                    startResourcePreview(.fixed(draft.source), imageDraft: draft.id)
                } else { showResourceHistory(.image, source: draft.source) }
            }
        }
        if let capture {
            registry.register(StandardActionCatalog.coreCaptureActions(workspace: self))
            capture.onFeedback = { [weak tasks] in tasks?.reportFeedback($0) }
            capture.onPublished = { [weak self] value, intent in
                guard let self else { return }
                _ = self.resources?.refreshAfterPublication()
                if let intent, self.previewIntentID == intent { self.startResourcePreview(.fixed(value.content.reference)) }
            }
        }
        if let ocr {
            registry.register(StandardActionCatalog.coreOCRActions(workspace: self))
            registry.register(StandardActionCatalog.coreOCROutputActions(workspace: self))
            installOCRSourceReveal(ocr)
            ocr.outputs?.onTaskSaved = { [weak tasks] in tasks?.synchronizeCleanDraft($0) }
            ocr.outputs?.onRecordSaved = { [weak records] in try records?.synchronizeCleanDraft($0) }
            ocr.outputs?.onTaskDescriptionSaved = { [weak tasks] in try tasks?.synchronizeSharedContent($0) }
            ocr.outputs?.onConfirmedContentChange = { [weak tasks] in tasks?.onConfirmedContentChange?() }
            ocr.outputs?.allowsTaskContentWrite = { [weak tasks] object in
                guard let tasks, tasks.documentEditingAvailable else { return false }
                return !tasks.definitions.hasDirtyDraft(object) && !tasks.hasPendingSharedContent(for: object)
            }
        }
        installCatalogQueries(objects)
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
        search.onOpen = { [weak self, weak search] in try await self?.presentOrdinarySearch($0, incoming: $1, origin: search) }
        search.awaitFilteredOpen = { [weak self] hit in try await self?.awaitFilteredResourcePresentation(hit) }
        tasks.commandBuffer.onChange = { [weak self] text in
            self?.searchInputChanged(text); self?.imageEdits?.captureCommandInput()
        }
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
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let filters = search.query.flatMap { $0.hasFilters ? $0 : nil }
        if empty, filters == nil {
            search.clear()
            if previewFromSearch { dismissPreview() }
            let pending = tasks.hasPendingWrite || records.hasPendingRequests || resources?.hasPendingRequests == true ||
                bookmarks?.pendingRequests.isEmpty == false
            tasks.reportFeedback(pending ? "core.tasks.uncertain" : "core.tasks.ready")
        } else if empty || Self.isOrdinarySearchInput(text) {
            invokeSearch(.query, input: .init(query: .init(library: library, text: text, localeIdentifier: searchLocaleIdentifier,
                types: filters?.types, directTags: filters?.directTags ?? []), immediately: false))
        } else {
            search.enterCommand()
        }
    }
    func replaceSearchPort(_ port: any ContentSearchPort) {
        savedDefinitionSearchReturn = nil
        search?.replace(port: port, objects: objects, library: library)
    }
    func presentSearch(_ opened: ContentSearchOpened, incoming: [RelationRef], source: CoreSearchSource? = nil) throws {
        try LibraryScope(library: library).validate(opened.hit.object.object)
        if try presentBookmarkSearch(opened) { return }
        if try presentTagSearch(opened) { return }
        if !hasPreview { previewReturnTab = navigation.selectedTab }
        if opened.hit.kind == .resource {
            guard opened.location == nil, opened.hit.documentVersion == nil,
                  let version = opened.hit.resourceVersion else { throw CoreContentFailure.invalidTarget }
            startResourcePreview(.fixed(version), searchSource: source ?? search?.source, searchHit: opened.hit)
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
        tableImport.cancel(); navigation.pageHelp.invalidate(); objects = port
        installBusinessHistory(port as? any BusinessHistoryPersistencePort)
        installCatalogQueries(port)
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

    func rememberReferenceTitle(_ title: String?, for object: ObjectRef) { referenceTitles[object] = title ?? "↗" }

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

    @discardableResult func open(_ target: ContentReference, position: BodyLocation.Position, command: CoreCommandSubmission? = nil) -> Bool {
        do {
            try LibraryScope(library: library).validate(target.object)
            if (try? resources?.readTarget(.reference(target.object))) != nil {
                guard position == .object else { throw ResourceValidation.invalidLocation }
                search?.enterCommand()
                startResourcePreview(target, command: command); return false
            }
            if let value = try bookmarks?.bookmarkIfPresent(target.object) {
                search?.enterCommand()
                try presentBookmark(value, for: target, position: position, command: command); return true
            }
            let value = try objects.readLocation(target, position: position)
            let location = BodyLocation(owner: target.object, position: position)
            guard value.object.owner.object == target.object, value.object.document.owner == value.object.owner,
                  value.location == location, value.object.document.contains(location) else { throw CoreContentFailure.invalidTarget }
            let next: CoreObjectPreview
            switch target {
            case .current: next = CoreObjectPreview(value, definition: try editableDefinition(for: value))
            case .fixed(let expected):
                guard value.object.document.version == expected else { throw DocumentObjectReadError.versionUnavailable }
                next = CoreObjectPreview(value, isFixed: true)
            }
            let incoming = try objects.readBacklinks(to: target.object)
            search?.enterCommand()
            cancelImageViewing()
            resourcePreviewGeneration = UUID(); resourcePreviewWork?.cancel(); resourcePreviewWork = nil; resourcePreview = nil
            if !hasPreview { previewReturnTab = navigation.selectedTab }
            metadataPreview = nil; previewFromSearch = false
            preview = next
            backlinks = incoming
            referenceTitles[target.object] = value.object.title ?? "↗"
            navigation.selectedTab = value.object.owner.kind == .record ? .diary : .allItems
            tasks.reportFeedback("content.location.opened"); return true
        } catch { tasks.reportFeedback("content.reference.unavailable"); return false }
    }

    func invokePreviewClose() {
        guard let action = registry.action(for: .init(CoreObjectOperation.close.rawValue)) as? CoreObjectAction else { return }
        let result = action.invokeClose()
        tasks.reportFeedback(result.messageKey)
    }

    func dismissPreview(returnToPreviousTab: Bool = true, closeImageEditor: Bool = true) {
        if closeImageEditor { imageEdits?.closeEditor() }
        ocr?.invalidateReadIntent()
        invalidateResourcePreview()
        preview = nil; metadataPreview = nil; previewFromSearch = false; backlinks = []
        if returnToPreviousTab, let previewReturnTab { navigation.selectedTab = previewReturnTab }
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

    func invalidateResourcePreview() {
        cancelImageViewing()
        resourcePreviewGeneration = UUID(); resourcePreviewWork?.cancel(); resourcePreviewWork = nil; resourcePreview = nil
    }
    func revealResources() { dismissPreview(); navigation.selectedTab = .attachments }

    @discardableResult func revealOCRRead(job: OCRJobRef, previewIntent: UUID, operation: UUID) -> Bool {
        guard previewIntentID == previewIntent, let ocr, !ocr.isRetired, ocr.selected == job,
              ocr.completedReadOperation == operation, let input = ocr.activeJob?.definition.pages.first else { return false }
        revealOCRSource(input)
        return true
    }

    private func installOCRSourceReveal(_ ocr: CoreOCRSession) {
        ocr.onReveal = { [weak self] input in
            guard let self else { return }
            let origin = resourcePreview?.reference.object == input.source.object ? resourcePreviewSearchSource : nil
            revealOCRSource(input, searchSource: origin)
        }
    }

    private func revealOCRSource(_ input: OCRInputPage, searchSource: CoreSearchSource? = nil) {
        let witness = ResourceLifecycleWitness(object: input.source.object, revision: input.sourceLifecycleRevision)
        guard let resources, (try? resources.requireActive(witness)) != nil else {
            showResourceHistory(.ocr, source: input.source); return
        }
        startResourcePreview(.fixed(input.source), page: input.page, searchSource: searchSource)
    }

    private func showResourceHistory(_ kind: CoreResourceRetainedHistory, source: ContentVersionRef) {
        if !hasPreview { previewReturnTab = navigation.selectedTab }
        invalidateResourcePreview()
        preview = nil; metadataPreview = nil; backlinks = []; previewFromSearch = false
        resourcePreview = .init(reference: .fixed(source), page: 1, history: kind)
        navigation.selectedTab = .attachments
    }

    private func installResourceLifecycleObservation() {
        resources?.onLifecycleRead = { [weak self] object, active in
            guard let self, let preview = resourcePreview, preview.reference.object == object,
                  (preview.inspection != nil) == active, preview.history == nil else { return }
            if !active, let draft = imageEdits?.activeDraft, draft.source.object == object {
                showResourceHistory(.image, source: draft.source)
            } else if !active, let source = ocr?.visibleSource, source.object == object {
                showResourceHistory(.ocr, source: source)
            } else { dismissPreview() }
        }
    }

    func startResourcePreview(_ reference: ContentReference, page: Int = 1,
                              command: CoreCommandSubmission? = nil, searchSource: CoreSearchSource? = nil,
                              searchHit: ContentSearchHit? = nil, imageDraft: UUID? = nil,
                              imageGallery: CoreResourceImageGallery? = nil, viewingOnly: Bool = false, inspection: ObjectRevisionRef? = nil,
                              afterPresentingInspection: (() -> Void)? = nil) {
        guard let resources else { tasks.reportFeedback("resources.unavailable"); return }
        if let searchSource {
            guard searchSession(for: searchSource) != nil else { tasks.reportFeedback("content.search.stale"); return }
        } else { search?.enterCommand() }
        let filteredSource = filteredResourceSearchSource(searchSource), smartInput = smartResourceSearchInput(searchSource)
        if let imageDraft {
            guard let draft = imageEdits?.activeDraft, draft.id == imageDraft, reference == .fixed(draft.source) else { return }
        } else { closeImageEditorForResourcePreview(viewingOnly: viewingOnly || filteredSource != nil) }
        let gallery = imageGallery ?? makeImageGallery(searchSource: searchSource), retainedInspection = currentTrashInspection
        let deferPresentation = retainedInspection != nil || filteredSource != nil
        let job = UUID(); resourcePreviewGeneration = job
        if !deferPresentation {
            presentResourcePreview(.init(id: job, reference: reference, page: page, searchSource: searchSource, inspection: inspection),
                fromSearch: searchSource != nil)
        }
        let shownTab = navigation.tabGeneration
        tasks.reportFeedback("resources.processing")
        resourcePreviewWork?.cancel()
        resourcePreviewWork = Task { [weak self] in
            do {
                let read: ResourceRead
                if let inspection {
                    let version: ContentVersionRef?
                    if case .fixed(let fixed) = reference { version = fixed } else { version = nil }
                    read = try await resources.inspect(inspection, version: version)
                } else { read = try await resources.openContent(reference) }
                if let searchHit, read.snapshot.metadata.reference != searchHit.object || read.snapshot.content.reference != searchHit.resourceVersion {
                    throw ContentSearchError.staleHit
                }
                let visual = try await Task.detached(priority: .userInitiated) { try CoreResourcePreviewDecoder().decode(read, page: page) }.value
                try await self?.recheckFilteredResource(filteredSource, source: searchSource, object: reference.object)
                guard let self, self.resourcePreviewGeneration == job,
                      self.acceptsInspectionRead(job, on: shownTab, initiallyPresented: afterPresentingInspection != nil && retainedInspection == nil)
                else { return }
                guard self.acceptsResourceSearch(searchSource, filtered: filteredSource != nil, on: shownTab, input: smartInput) else { return }
                if let retainedInspection {
                    guard self.currentTrashInspection?.id == retainedInspection.id,
                          command.map(resources.commandBuffer.matches) != false else { self.resourcePreviewWork = nil; return }
                }
                if let inspection {
                    guard try resources.readRecycled(.reference(inspection.object)).metadata.reference == inspection else {
                        throw ResourceValidation.unavailableLifecycle
                    }
                } else { try resources.requireActive(.init(read.snapshot.metadata)) }
                let incoming = inspection == nil ? try self.objects.readBacklinks(to: reference.object) : []
                let shown = CoreResourcePresentation(id: inspection == nil && filteredSource == nil ? UUID() : job, reference: reference, page: page,
                    searchSource: searchSource, inspection: inspection, read: read, visual: visual)
                if deferPresentation { self.finishDeferredResourcePreview(shown, searchSource: searchSource, viewingOnly: viewingOnly) }
                else { self.resourcePreview = shown }
                if inspection != nil { afterPresentingInspection?() }
                if inspection == nil, read.content.mediaType.hasPrefix("image/"), let presentation = self.resourcePreview {
                    self.imageViewer.attach(read, previewID: presentation.id,
                        gallery: gallery.resolving(reference, displayed: read.content.reference), resources: resources)
                }
                self.backlinks = incoming
                self.referenceTitles[reference.object] = read.snapshot.metadata.name
                self.tasks.reportFeedback("content.location.opened")
                if let command {
                    if searchSource != nil, let query = self.previewSearchQuery, resources.commandBuffer.matches(command) {
                        self.restoreSearchInput(query.text)
                    } else { resources.commandBuffer.acknowledge(command) }
                }
                self.resourcePreviewWork = nil
            } catch {
                guard let self, self.resourcePreviewGeneration == job,
                      self.acceptsInspectionRead(job, on: shownTab, initiallyPresented: afterPresentingInspection != nil && retainedInspection == nil),
                      filteredSource == nil || self.acceptsResourceSearch(searchSource, filtered: true, on: shownTab, input: smartInput) else { return }
                if let retainedInspection, self.currentTrashInspection?.id != retainedInspection.id ||
                    command.map(resources.commandBuffer.matches) == false {
                    self.resourcePreviewWork = nil
                    return
                }
                let key = CoreResourcePresentation.errorKey(error)
                if !deferPresentation {
                    self.resourcePreview = .init(id: inspection == nil ? UUID() : job, reference: reference, page: page, inspection: inspection, errorKey: key)
                }
                self.tasks.reportFeedback(key); self.resourcePreviewWork = nil
            }
        }
    }

    private func acceptsInspectionRead(_ job: UUID, on initialTab: UUID, initiallyPresented: Bool) -> Bool {
        guard initiallyPresented, navigation.tabGeneration != initialTab else { return true }
        if resourcePreview?.id == job { resourcePreview = nil; previewReturnTab = nil }
        resourcePreviewWork = nil
        return false
    }

    func presentResourcePreview(_ value: CoreResourcePresentation, fromSearch: Bool) {
        cancelImageViewing()
        if !hasPreview { previewReturnTab = navigation.selectedTab }
        preview = nil; metadataPreview = nil; backlinks = []
        previewFromSearch = fromSearch
        resourcePreview = value
        navigation.selectedTab = .attachments
    }
}
