import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreTaskSearchReturn: Equatable {
    let query: ContentSearchQuery
    let object: ObjectRef
    let selection: UUID
    let tab: UUID
    let port: UUID
}

extension CoreWorkspaceSession {
    var definitionSearchReturn: CoreTaskSearchReturn? {
        guard tasks.documentEditingAvailable, !hasPreview, let ticket = savedDefinitionSearchReturn, navigation.selectedTab == .allItems,
              navigation.tabGeneration == ticket.tab, search?.library == ticket.query.library,
              tasks.definitionEditing == ticket.object, tasks.editorSelectionGeneration == ticket.selection,
              tasks.documentPortGeneration == ticket.port else { return nil }
        return ticket
    }

    func editableDefinition(for located: LocatedDocumentSnapshot, expected: ObjectRevisionRef? = nil) throws -> ObjectRevisionRef? {
        guard located.object.owner.kind == .taskDescription, tasks.definitions.isAvailable else { return nil }
        let content = try tasks.definitions.read(.definition(located.object.owner.object), library: library)
        guard content.document == located.object.document, expected.map({ content.definition.reference == $0 }) ?? true else {
            throw ContentSearchError.staleHit
        }
        return content.definition.kind == .repeating ? content.definition.reference : nil
    }

    func editPreviewedTask(_ source: CoreObjectPreview, tab: UUID, port: UUID) {
        guard tasks.documentEditingAvailable, preview === source, navigation.tabGeneration == tab, tasks.documentPortGeneration == port,
              let reference = source.definition else { return }
        let searchSource = previewSearchQuery == nil ? nil : search?.source
        let smartReturn = currentSmartReturn
        let originalQuery = searchSource == nil ? nil : search?.query
        do {
            let content = try tasks.definitions.read(.definition(reference.object), library: library)
            guard content.definition.reference == reference, content.document == source.object.document,
                  preview === source, navigation.tabGeneration == tab, tasks.documentPortGeneration == port,
                  tasks.invoke(.open, input: .init(definitionContent: content)) else { throw ContentSearchError.staleHit }
            let location = source.document.location
            dismissPreview()
            navigation.selectedTab = .allItems
            tasks.activeSharedDraft?.document.location = location
            if let smartReturn { rememberSmartReturn(smartReturn.collection, object: reference.object) }
            if let originalQuery, let searchSource, search?.accepts(searchSource) == true {
                savedDefinitionSearchReturn = .init(query: originalQuery, object: reference.object, selection: tasks.editorSelectionGeneration,
                    tab: navigation.tabGeneration, port: tasks.documentPortGeneration)
                search?.dismissResultsForNavigation()
            }
        } catch { tasks.reportFeedback("content.reference.unavailable") }
    }
}

extension CoreWorkspaceSession {
    func objectTarget(_ word: CommandWord, owner: String) throws -> ObjectRef {
        let object: ObjectRef
        if owner == "resource" {
            guard let object = try resourceTarget(word) else { throw CoreContentFailure.invalidTarget }; return object
        }
        if owner == "bookmark", let bookmarks { return try bookmarks.readTarget(word).reference.object }
        if owner == "record" { object = try records.commandTarget(word).metadata.reference.object }
        else if owner == "task" {
            // 明确对象引用不需要把多执行定义降为某个执行；对象只读端口负责对象类型和可用性。
            if case .lookup(.definition(let ref)) = try CommandTargetResolver.classify(word, in: .init(library: library)) {
                guard let value = try objects.readObjectDocument(ref), value.owner.kind == .taskDescription else {
                    throw CoreContentFailure.invalidTarget
                }
                return ref
            }
            if let content = try tasks.sharedCommandTarget(word, allowsOccurrence: true) {
                return content.definition.reference.object
            }
            object = try tasks.documentCommandTarget(word).definition.reference.object
        } else { throw CoreContentFailure.invalidTarget }
        return object
    }
    func owns(_ editor: CoreDocumentEditorSession) -> Bool {
        tasks.documentEditingAvailable && (records.writableDocuments.contains { $0 === editor } ||
            tasks.editableSharedDrafts.values.contains { $0.document === editor })
    }

    func editor(_ id: UUID) -> CoreDocumentEditorSession? {
        guard tasks.documentEditingAvailable else { return nil }
        return records.writableDocuments.first { $0.id == id } ??
            tasks.editableSharedDrafts.values.map(\.document).first { $0.id == id }
    }

    func retireDocumentAccess() {
        navigation.pageHelp.invalidate()
        dashboard.invalidate()
        tasks.retireDocumentEditing()
        records.recycling.retire()
        trash?.retire()
        collections?.retireSmartSearch()
        referencePicker = nil
        savedDefinitionSearchReturn = nil
    }
}

extension CoreWorkspaceSession {
    func installDocumentLifecycleObservation() {
        tasks.recycling.present = { [weak self] in self?.presentRecycledTask($0) }
        tasks.recycling.lifecycleChanged = { [weak self] object, active in
            guard let self, let preview, preview.object.owner.object == object, preview.isRecycledTask == active else { return }
            dismissPreview()
        }
        records.onInspectRecycled = { [weak self] in self?.presentRecycledRecord($0) }
        records.onLifecycleRead = { [weak self] object, active in
            if let self, let preview, preview.object.owner.object == object, preview.isRecycledRecord == active { dismissPreview() }
        }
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

    private func presentRecycledTask(_ value: TaskDefinitionContent) {
        guard tasks.documentEditingAvailable, value.definition.isRecycled else { return }
        search?.enterCommand()
        dismissPreview()
        let document = value.document
        let projection = ObjectDocumentSnapshot(owner: document.owner, title: value.definition.title, document: document)
        preview = CoreObjectPreview(.init(object: projection, location: .init(owner: document.owner.object, position: .object)),
            isRecycledTask: true)
        previewReturnTab = .allItems
        navigation.selectedTab = .allItems
    }
}
