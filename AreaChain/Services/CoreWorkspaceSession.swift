import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Observation

struct CoreReferencePickerState {
    let editorID: UUID
    let replacing: BodyBlockID?
}

@MainActor @Observable
final class CoreObjectPreview {
    let object: ObjectDocumentSnapshot
    let document: CoreDocumentEditorSession
    init(_ value: LocatedDocumentSnapshot) {
        object = value.object; document = CoreDocumentEditorSession(value.object.document)
        document.location = value.location.position
    }
}

/// 只装配当前QA的真实服务与既有工作台导航，不构造生产依赖或第二套内容模型。
@MainActor @Observable
final class CoreWorkspaceSession {
    let tasks: CoreTaskSession
    let records: CoreRecordSession
    private(set) var objects: any DocumentObjectPersistencePort
    let navigation: WorkspaceNavigation
    var referencePicker: CoreReferencePickerState?
    var preview: CoreObjectPreview?
    private(set) var metadataPreview: ContentSearchHit?
    var hasPreview: Bool { preview != nil || metadataPreview != nil }
    private var previewFromSearch = false
    var previewSearchQuery: ContentSearchQuery? { previewFromSearch ? search?.query : nil }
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
         navigation: WorkspaceNavigation, searchPort: (any ContentSearchPort)? = nil) {
        self.tasks = tasks; self.records = records; self.objects = objects; self.navigation = navigation
        registry.register(StandardActionCatalog.coreRecordActions(records: records, reveal: { [weak self] in
            self?.dismissPreview(); self?.navigation.selectedTab = .diary
        }))
        registry.register(StandardActionCatalog.coreDocumentActions(workspace: self))
        registry.register(StandardActionCatalog.coreObjectActions(workspace: self))
        registry.register(StandardActionCatalog.coreSearchActions(workspace: self))
        if let searchPort { installSearch(searchPort) }
        tasks.revealEditor = { [weak self] in
            self?.dismissPreview(); self?.navigation.selectedTab = .allItems
        }
        tasks.commandRouter = { [weak self] source in self?.submit(source) ?? false }
    }

    @discardableResult func invokeRecord(_ operation: CoreRecordOperation, input: CoreRecordActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.rawValue)) as? CoreRecordAction else { return false }
        let result = action.invoke(input)
        tasks.reportFeedback(result.messageKey)
        return result.success
    }

    @discardableResult func submit(_ source: String) -> Bool {
        do {
            switch try CommandParser.parse(source) {
            case .search(let query):
                return invokeSearch(.query, input: .init(text: query))
            case .help:
                showsCommandHelp = true; tasks.reportFeedback("content.command.help"); return true
            case .command(let syntax):
                let registered = registry.allActions.compactMap { $0 as? any CoreCommandAction }
                let bound = try CommandBinder.bind(syntax, registrations: registered.map(\.registration))
                guard bound.steps.count == 1, let step = bound.steps.first,
                      let action = registry.action(for: .init(step.registration.contract.id)) as? any CoreCommandAction else {
                    throw CoreContentFailure.invalidTarget
                }
                let result = try action.performCommand(step, source: source)
                tasks.reportFeedback(result.messageKey)
                return result.success
            }
        } catch { tasks.reportFeedback("core.tasks.invalid"); return false }
    }

    private func installSearch(_ port: any ContentSearchPort) {
        let search = CoreSearchSession(port: port, objects: objects, library: library)
        self.search = search
        search.onOpen = { [weak self] opened, incoming in try self?.presentSearch(opened, incoming: incoming) }
        tasks.commandBuffer.onChange = { [weak self] text in self?.searchInputChanged(text) }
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
            tasks.reportFeedback(tasks.pendingRequest == nil && !records.hasPendingRequests ? "core.tasks.ready" : "core.tasks.uncertain")
        } else if case .search = try? CommandParser.parse(text) {
            invokeSearch(.query, input: .init(text: text, immediately: false))
        } else {
            search.enterCommand()
        }
    }

    func replaceSearchPort(_ port: any ContentSearchPort) { search?.replace(port: port, objects: objects, library: library) }
    func cancelSearchBeforeStoreClose() { search?.cancel() }

    private func presentSearch(_ opened: ContentSearchOpened, incoming: [RelationRef]) throws {
        try LibraryScope(library: library).validate(opened.hit.object.object)
        if !hasPreview { previewReturnTab = navigation.selectedTab }
        if let located = opened.location {
            guard located.object.owner.object == opened.hit.object.object else { throw CoreContentFailure.invalidTarget }
            preview = CoreObjectPreview(located); metadataPreview = nil
        } else {
            guard opened.hit.kind == .task, opened.hit.documentVersion == nil else { throw CoreContentFailure.invalidTarget }
            preview = nil; metadataPreview = opened.hit
        }
        previewFromSearch = true; backlinks = incoming
        navigation.selectedTab = opened.hit.kind == .record ? .diary : .allItems
        tasks.reportFeedback(opened.location == nil ? "content.search.noBody" : "content.location.opened")
    }

    func replaceObjectPort(_ port: any DocumentObjectPersistencePort) { objects = port }

    func draftEditor(_ word: CommandWord, owner: String) throws -> CoreDocumentEditorSession {
        if owner == "task" { return try tasks.documentDraftTarget(word).document }
        guard owner == "record" else { throw CoreContentFailure.invalidTarget }
        let object = try records.commandDraftTarget(word)
        if object == records.creator.document.baseline.owner.object { return records.creator.document }
        guard let draft = records.drafts[object] else { throw CoreContentFailure.invalidTarget }
        return draft.document
    }

    func objectTarget(_ word: CommandWord, owner: String) throws -> ObjectRef {
        let object: ObjectRef
        if owner == "record" { object = try records.commandTarget(word).metadata.reference.object }
        else if owner == "task" {
            // 明确对象引用不需要把多执行定义降为某个执行；对象只读端口负责对象类型和可用性。
            if case .lookup(.definition(let ref)) = try CommandTargetResolver.classify(word, in: .init(library: library)) {
                guard let value = try objects.readObjectDocument(ref), value.owner.kind == .taskDescription else {
                    throw CoreContentFailure.invalidTarget
                }
                return ref
            }
            object = try tasks.documentCommandTarget(word).definition.reference.object
        } else { throw CoreContentFailure.invalidTarget }
        return object
    }

    func owns(_ editor: CoreDocumentEditorSession) -> Bool {
        records.creator.document === editor || records.drafts.values.contains { $0.document === editor } ||
            tasks.editDrafts.values.contains { $0.document === editor }
    }

    func editor(_ id: UUID) -> CoreDocumentEditorSession? {
        if records.creator.document.id == id { return records.creator.document }
        return records.drafts.values.map(\.document).first { $0.id == id } ??
            tasks.editDrafts.values.map(\.document).first { $0.id == id }
    }

    @discardableResult func applyDocument(_ operation: CoreDocumentOperation, editor: CoreDocumentEditorSession) -> Bool {
        guard let action = registry.action(for: .init(CoreDocumentActionKind.kind(operation).rawValue)) as? CoreDocumentAction else { return false }
        let result = action.invokeDraft(operation, editor: editor)
        tasks.reportFeedback(result.messageKey)
        return result.success
    }

    func documentActions(_ editor: CoreDocumentEditorSession, save: @escaping () -> Void,
                         discard: @escaping () -> Void) -> CoreDocumentEditorActions {
        .init(apply: { [weak self] in self?.applyDocument($0, editor: editor) }, save: save, discard: discard,
            insertReference: { [weak self] in self?.referencePicker = .init(editorID: editor.id, replacing: nil) },
            changeReference: { [weak self] in self?.referencePicker = .init(editorID: editor.id, replacing: $0) },
            openReference: { [weak self] in self?.open($0.target, position: .object) },
            locate: { [weak self] in self?.open(.current(editor.document.owner.object), position: $0) },
            referenceTitle: { [weak self] in self?.referenceTitles[$0.target.object] ?? "↗" })
    }

    func referenceDisplayTitle(_ object: ObjectRef) -> String? {
        if let title = referenceTitles[object] { return title }
        do {
            try LibraryScope(library: library).validate(object)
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

    func chooseReference(_ object: ObjectRef, fixed: Bool) {
        guard let picker = referencePicker, let editor = editor(picker.editorID) else { return }
        do {
            guard let value = try objects.readObjectDocument(object) else { throw DocumentObjectReadError.missingObject }
            let target: ContentReference = fixed ? .fixed(value.document.version) : .current(object)
            referenceTitles[object] = value.title ?? "↗"
            let applied: Bool
            if let block = picker.replacing { applied = applyDocument(.replaceReference(block, target), editor: editor) }
            else { applied = applyDocument(.insertReference(target, before: nil), editor: editor) }
            if applied { referencePicker = nil }
        } catch { tasks.reportFeedback("content.reference.unavailable") }
    }

    @discardableResult func open(_ target: ContentReference, position: BodyLocation.Position) -> Bool {
        do {
            try LibraryScope(library: library).validate(target.object)
            let value = try objects.readLocation(target, position: position)
            let incoming = try objects.readBacklinks(to: target.object)
            if !hasPreview { previewReturnTab = navigation.selectedTab }
            metadataPreview = nil; previewFromSearch = false
            preview = CoreObjectPreview(value)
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

    func dismissPreview() {
        preview = nil; metadataPreview = nil; previewFromSearch = false; backlinks = []
        if let previewReturnTab { navigation.selectedTab = previewReturnTab }
        previewReturnTab = nil
    }

    func prepareToClose() -> Bool {
        guard tasks.prepareToClose() else { return false }
        guard records.prepareToClose() else { tasks.reportFeedback(records.messageKey); return false }
        search?.cancel()
        return true
    }
}
