import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreReferencePickerState: Identifiable {
    let id = UUID()
    let editorID: UUID
    let replacing: BodyBlockID?
    var tableImport: CoreTableImportContext?
}

@MainActor struct CoreReferencePickerTicket {
    private let picker: UUID
    private let generation: UUID
    private let storage: UUID
    private let selection: UUID
    private let tab: UUID

    init?(_ workspace: CoreWorkspaceSession) {
        guard let current = workspace.referencePicker, let editor = workspace.editor(current.editorID) else { return nil }
        let task = editor.document.owner.kind == .taskDescription
        picker = current.id; generation = editor.editGeneration
        storage = task ? workspace.tasks.documentPortGeneration : workspace.records.documentPortGeneration
        selection = task ? workspace.tasks.editorSelectionGeneration : workspace.records.editorSelectionGeneration
        tab = workspace.navigation.tabGeneration
    }

    func matches(_ workspace: CoreWorkspaceSession) -> Bool {
        guard let current = Self(workspace) else { return false }
        return picker == current.picker && generation == current.generation && storage == current.storage &&
            selection == current.selection && tab == current.tab
    }
}

@MainActor struct CoreTableImportContext {
    let tab: UUID
    let preview: UUID
    let selection: UUID
    let storage: UUID
    let resources: UUID?
    let drafts: [UUID: UUID]
    let command: CoreCommandSubmission?

    init(_ target: CoreDocumentCommandTarget, in workspace: CoreWorkspaceSession, command: CoreCommandSubmission?) {
        tab = workspace.navigation.tabGeneration
        preview = workspace.previewIntentID
        selection = Self.selection(target, workspace)
        storage = Self.storage(target, workspace)
        resources = workspace.resources?.resourcePortGeneration
        drafts = Self.draftStamps(target, workspace)
        self.command = command
    }

    func isCurrent(in workspace: CoreWorkspaceSession) -> Bool {
        tab == workspace.navigation.tabGeneration && preview == workspace.previewIntentID &&
            resources == workspace.resources?.resourcePortGeneration &&
            (command.map(workspace.tasks.commandBuffer.matches) ?? true)
    }

    func matches(_ target: CoreDocumentCommandTarget, in workspace: CoreWorkspaceSession) -> Bool {
        isCurrent(in: workspace) && storage == Self.storage(target, workspace) &&
            selection == Self.selection(target, workspace) && drafts == Self.draftStamps(target, workspace)
    }

    private static func selection(_ target: CoreDocumentCommandTarget, _ workspace: CoreWorkspaceSession) -> UUID {
        target.document.owner.kind == .taskDescription
            ? workspace.tasks.editorSelectionGeneration : workspace.records.editorSelectionGeneration
    }

    private static func storage(_ target: CoreDocumentCommandTarget, _ workspace: CoreWorkspaceSession) -> UUID {
        target.document.owner.kind == .taskDescription ? workspace.tasks.documentPortGeneration : workspace.records.documentPortGeneration
    }

    private static func draftStamps(_ target: CoreDocumentCommandTarget, _ workspace: CoreWorkspaceSession) -> [UUID: UUID] {
        let editors: [CoreDocumentEditorSession]
        switch target {
        case .draft(let editor): editors = workspace.owns(editor) ? [editor] : []
        case .task(let value):
            editors = workspace.tasks.definitions.drafts[value.definition.reference.object].map { [$0.document] } ?? []
        case .taskDefinition(let value):
            editors = workspace.tasks.definitions.drafts[value.definition.reference.object].map { [$0.document] } ?? []
        case .record(let value): editors = workspace.records.drafts[value.metadata.reference.object].map { [$0.document] } ?? []
        }
        return Dictionary(uniqueKeysWithValues: editors.map { ($0.id, $0.editGeneration) })
    }
}

@MainActor final class CoreDocumentTableImport {
    private(set) var work: Task<Void, Never>?

    func begin(_ target: CoreDocumentCommandTarget, before: BodyBlockID?, command: CoreCommandSubmission?,
               workspace: CoreWorkspaceSession, source: () throws -> ContentVersionRef,
               apply: @escaping (CoreDocumentOperation) throws -> CoreCommandResult) throws -> CoreCommandResult {
        guard let resources = workspace.resources else { throw CoreContentFailure.invalidTarget }
        guard work == nil else { return .init(success: false, messageKey: "content.table.csv.processing") }
        let context = CoreTableImportContext(target, in: workspace, command: command)
        if isDirty(target, in: workspace) { return .init(success: false, messageKey: "content.draft.commandBlocked") }
        let version = try source()
        guard context.matches(target, in: workspace) else { return .init(success: false, messageKey: "content.table.csv.changed") }
        work = Task { [weak self, weak workspace] in
            guard let self else { return }
            defer { self.work = nil }
            guard !Task.isCancelled, let workspace, context.matches(target, in: workspace) else { return }
            do {
                let rows = try await resources.readTableCSV(version)
                try Task.checkCancellation()
                guard context.isCurrent(in: workspace) else { return }
                guard context.matches(target, in: workspace) else { workspace.tasks.reportFeedback("content.table.csv.changed"); return }
                let table = try CoreDocumentOperations.table(rows: rows)
                workspace.tasks.reportFeedback(try apply(.importCSV(table, before: before)))
            } catch {
                guard !Task.isCancelled, context.isCurrent(in: workspace) else { return }
                workspace.tasks.reportFeedback(Self.feedback(error))
            }
        }
        return .init(success: false, messageKey: "content.table.csv.processing")
    }

    func cancel() { work?.cancel() }

    private func isDirty(_ target: CoreDocumentCommandTarget, in workspace: CoreWorkspaceSession) -> Bool {
        switch target {
        case .draft(let editor): return !workspace.owns(editor)
        case .record(let value): return workspace.records.isDirty(value.metadata.reference.object)
        case .task(let value):
            return workspace.tasks.hasPendingWrite || workspace.tasks.definitions.hasDirtyDraft(value.definition.reference.object)
        case .taskDefinition(let value):
            return workspace.tasks.hasPendingWrite || workspace.tasks.definitions.hasDirtyDraft(value.definition.reference.object)
        }
    }

    private static func feedback(_ error: Error) -> String {
        switch error {
        case DocumentTableCSVError.byteLimit, DocumentTableCSVError.shapeLimit, ResourceValidation.byteBudget: "content.table.csv.limit"
        case is DocumentTableCSVError: "content.table.csv.invalid"
        default: "content.table.csv.readFailed"
        }
    }
}

extension CoreWorkspaceSession {
    func chooseReference(_ object: ObjectRef, fixed: Bool, expected: ContentVersionRef? = nil, ticket: CoreReferencePickerTicket? = nil) {
        guard ticket?.matches(self) ?? true, let picker = referencePicker, let editor = editor(picker.editorID) else { return }
        if let context = picker.tableImport { chooseTableCSV(object, editor: editor, context: context); return }
        do {
            let target: ContentReference
            if let resource = try? resources?.readTarget(.reference(object)) {
                target = fixed ? .fixed(resource.content.reference) : .current(object)
                rememberReferenceTitle(resource.metadata.name, for: object)
            } else if let value = try? currentBookmark(object) {
                target = try bookmarkReference(object, fixed: fixed)
                rememberReferenceTitle(value.displayTitle, for: object)
            } else if fixed, let expected {
                guard expected.object == object else { throw DocumentObjectReadError.versionUnavailable }
                let value = try objects.readLocation(.fixed(expected), position: .object)
                guard value.object.document.version == expected else { throw DocumentObjectReadError.versionUnavailable }
                target = .fixed(expected)
                rememberReferenceTitle(value.object.title, for: object)
            } else {
                guard let value = try objects.readObjectDocument(object) else { throw DocumentObjectReadError.missingObject }
                target = fixed ? .fixed(value.document.version) : .current(object)
                rememberReferenceTitle(value.title, for: object)
            }
            guard ticket?.matches(self) ?? true else { return }
            let applied: Bool
            if let block = picker.replacing { applied = applyDocument(.replaceReference(block, target), editor: editor) }
            else { applied = applyDocument(.insertReference(target, before: nil), editor: editor) }
            if applied { referencePicker = nil }
        } catch { tasks.reportFeedback("content.reference.unavailable") }
    }

    func dismissReferencePicker(_ id: UUID) {
        if referencePicker?.id == id { referencePicker = nil }
    }

    func documentActions(_ editor: CoreDocumentEditorSession, save: @escaping () -> Void,
                         discard: @escaping () -> Void) -> CoreDocumentEditorActions {
        var actions = CoreDocumentEditorActions(apply: { [weak self] in self?.applyDocument($0, editor: editor) }, save: save, discard: discard,
            insertReference: { [weak self] in self?.beginReferencePicker(editor, replacing: nil) },
            changeReference: { [weak self] in self?.beginReferencePicker(editor, replacing: $0) },
            openReference: { [weak self] in self?.open($0.target, position: .object) },
            locate: { [weak self] in self?.open(.current(editor.document.owner.object), position: $0) },
            referenceTitle: { [weak self] in self?.cachedReferenceDisplayTitle($0.target.object) ?? "↗" })
        if resources != nil, owns(editor) {
            actions.importCSV = { [weak self] in
                guard let self, self.canPresentReferencePicker(editor) else { return }
                self.referencePicker = .init(editorID: editor.id, replacing: nil, tableImport: .init(.draft(editor), in: self, command: nil))
            }
        }
        if let resourceDelivery, owns(editor) {
            actions.exportCSV = { [weak self] baseline, seen in self?.exportSavedTable(baseline, seen: seen) }
            actions.tableDelivery = .init(session: resourceDelivery, owner: editor.document.owner, invoke: { [weak self] operation, id in
                _ = self?.invokeResourceDelivery(operation, input: .init(request: id, tableOwner: editor.document.owner))
            })
        }
        return actions
    }

    private func beginReferencePicker(_ editor: CoreDocumentEditorSession, replacing: BodyBlockID?) {
        guard canPresentReferencePicker(editor) else { return }
        let recordsRead = records.refreshReferenceCandidates()
        referencePicker = .init(editorID: editor.id, replacing: replacing)
        if !recordsRead { tasks.reportFeedback("records.list.refreshNeeded") }
    }

    private func canPresentReferencePicker(_ editor: CoreDocumentEditorSession) -> Bool {
        guard owns(editor) else { return false }
        if editor.document.owner.kind == .taskDescription {
            return navigation.selectedTab == .allItems && tasks.activeSharedDraft?.document === editor
        }
        return true
    }

    func chooseTableCSV(_ object: ObjectRef, editor: CoreDocumentEditorSession, context: CoreTableImportContext) {
        do {
            guard context.matches(.draft(editor), in: self), let resources,
                  let action = registry.action(for: .init(CoreDocumentActionKind.importCSV.rawValue)) as? CoreDocumentAction else {
                throw CoreContentFailure.invalidTarget
            }
            let result = try action.beginImport(.draft(editor)) { try resources.readTarget(.reference(object)).content.reference }
            referencePicker = nil
            tasks.reportFeedback(result)
        } catch { tasks.reportFeedback("content.table.csv.changed") }
    }
}
