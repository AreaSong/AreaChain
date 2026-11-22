import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreReferencePickerState {
    let editorID: UUID
    let replacing: BodyBlockID?
    var tableImport: CoreTableImportContext?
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
            editors = workspace.tasks.editDrafts.values.filter { $0.baseline.definition.reference.object == value.definition.reference.object }
                .map(\.document)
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
            return workspace.tasks.hasPendingWrite || workspace.tasks.editDrafts.values.contains {
                $0.baseline.definition.reference.object == value.definition.reference.object && ($0.isDirty || $0.document.pending != nil)
            }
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
    func documentActions(_ editor: CoreDocumentEditorSession, save: @escaping () -> Void,
                         discard: @escaping () -> Void) -> CoreDocumentEditorActions {
        var actions = CoreDocumentEditorActions(apply: { [weak self] in self?.applyDocument($0, editor: editor) }, save: save, discard: discard,
            insertReference: { [weak self] in self?.referencePicker = .init(editorID: editor.id, replacing: nil) },
            changeReference: { [weak self] in self?.referencePicker = .init(editorID: editor.id, replacing: $0) },
            openReference: { [weak self] in self?.open($0.target, position: .object) },
            locate: { [weak self] in self?.open(.current(editor.document.owner.object), position: $0) },
            referenceTitle: { [weak self] in self?.cachedReferenceDisplayTitle($0.target.object) ?? "↗" })
        if resources != nil, owns(editor) {
            actions.importCSV = { [weak self] in
                guard let self, self.owns(editor) else { return }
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
