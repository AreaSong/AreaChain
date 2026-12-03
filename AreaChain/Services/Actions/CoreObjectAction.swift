import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreObjectOperation: String, CaseIterable {
    case open = "content.open", backlinks = "content.backlinks", close = "content.close"
    var english: String {
        switch self {
        case .open: "open"
        case .backlinks: "backlinks"
        case .close: "close"
        }
    }
    var chinese: String {
        switch self {
        case .open: "打开"
        case .backlinks: "反向引用"
        case .close: "返回编辑"
        }
    }
    var registration: CommandRegistration {
        .init(contract: .init(id: rawValue, version: 1), syntax: .init(
            paths: [["content", english], ["正文", chinese]],
            parameters: self == .close ? [] : [.init(key: "target", type: .target, required: true, positional: true),
                .init(key: "owner", type: .choice(["task", "record", "resource", "bookmark"]), required: true),
                .init(key: "version", type: .text), .init(key: "block", type: .text),
                .init(key: "row", type: .text), .init(key: "column", type: .text)], input: .none, output: .none))
    }
}

@MainActor final class CoreObjectAction: BaseAction, CoreCommandAction {
    let operation: CoreObjectOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }
    init(_ operation: CoreObjectOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.rawValue), titleKey: operation.rawValue,
            englishTitle: operation.english, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .diary, recordsUndo: false)
    }
    func invokeClose() -> CoreCommandResult {
        guard let workspace, operation == .close, workspace.hasPreview || workspace.currentSmartReturn != nil || workspace.canReturnFromTagSearch ||
                workspace.definitionSearchReturn != nil || workspace.ocr?.phase == .reading || workspace.ocr?.completedReadOperation != nil else {
            return .init(success: false, messageKey: "core.tasks.invalid")
        }
        if let dashboard = workspace.currentDashboardReturn {
            let returned = workspace.invokeDashboard(.back, input: .init(returnID: dashboard.id))
            return .init(success: returned, messageKey: returned ? "core.dashboard.ready" : "core.dashboard.stale")
        }
        if let ticket = workspace.currentSmartReturn {
            do {
                try workspace.returnToSmartCollection(ticket.id)
                return .init(success: true, messageKey: "collections.processing")
            } catch { return .init(success: false, messageKey: "content.search.stale") }
        }
        if workspace.currentTrashInspection != nil {
            let returned = workspace.returnToTrash(nil)
            return .init(success: returned, messageKey: returned ? "core.trash.ready" : "core.trash.stale")
        }
        let searchQuery = workspace.previewSearchQuery
        let definitionQuery = workspace.definitionSearchReturn?.query
        workspace.dismissPreview()
        if definitionQuery != nil { workspace.savedDefinitionSearchReturn = nil }
        workspace.tags?.searchReturn = nil
        if let query = definitionQuery ?? searchQuery.flatMap({ $0.hasFilters ? $0 : nil }) {
            workspace.search?.search(query, immediately: true)
        } else if searchQuery != nil { workspace.search?.revealResults() }
        return .init(success: true, messageKey: "core.tasks.ready")
    }

    /// 目标页由切页动作决定。这里执行原预览清退，跳过返回来源页的异步读取。
    func closeForTabNavigation() -> String? {
        guard let workspace, operation == .close, workspace.registry.action(for: id) === self else { return "nav.tab.stale" }
        if let object = workspace.resourcePreview?.reference.object ?? workspace.preview?.object.owner.object ?? workspace.visibleTabEditorOwner,
           let pending = workspace.pendingOutputOnPage(object) { return pending }
        let imageEditorOnPage = workspace.resourcePreview.map {
            $0.reference.object == workspace.imageEdits?.activeDraft?.source.object
        } == true
        if !imageEditorOnPage { workspace.imageEdits?.invalidatePresentationIntent() }
        if workspace.hasPreview {
            workspace.dismissPreview(returnToPreviousTab: false, closeImageEditor: imageEditorOnPage)
        } else {
            workspace.ocr?.invalidateReadIntent()
            workspace.invalidateResourcePreview()
        }
        if workspace.trash?.inspection != nil { workspace.clearTrashInspection() }
        workspace.collections?.smartReturn = nil
        workspace.savedDefinitionSearchReturn = nil
        workspace.tags?.searchReturn = nil
        return nil
    }
    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace else { throw CoreContentFailure.invalidTarget }
        if operation == .close {
            let submitted = workspace.tasks.commandBuffer.capture(source)
            if let ticket = workspace.currentSmartReturn {
                try workspace.returnToSmartCollection(ticket.id, command: submitted)
                return .init(success: true, messageKey: "collections.processing")
            }
            let query = workspace.previewSearchQuery
            let result = invokeClose()
            if result.success {
                if let query, workspace.tasks.commandBuffer.matches(submitted) { workspace.restoreSearchInput(query.text) }
                else { workspace.tasks.commandBuffer.acknowledge(submitted) }
            }
            return result
        }
        guard case .target(let word) = step.parameters["target"]?.first,
              case .choice(let owner) = step.parameters["owner"]?.first else { throw CoreContentFailure.invalidTarget }
        let buffer = workspace.tasks.commandBuffer, submitted = buffer.capture(source)
        guard buffer.matches(submitted) else { throw CoreContentFailure.invalidTarget }
        let object = try workspace.objectTarget(word, owner: owner)
        func uuid(_ name: String) throws -> UUID? {
            guard let item = step.parameters[name]?.first else { return nil }
            guard case .text(let text) = item, let id = UUID(uuidString: text) else { throw CoreContentFailure.invalidTarget }
            return id
        }
        let version = try uuid("version"), block = try uuid("block"), row = try uuid("row"), column = try uuid("column")
        let position: BodyLocation.Position
        if let block, let row, let column { position = .tableCell(block: .init(rawValue: block), row: .init(rawValue: row), column: .init(rawValue: column)) }
        else if let block, row == nil, column == nil { position = .block(.init(rawValue: block)) }
        else if block == nil, row == nil, column == nil { position = .object }
        else { throw CoreContentFailure.invalidTarget }
        let reference: ContentReference = version.map { .fixed(.init(object: object, contentRevision: .init(rawValue: $0))) } ?? .current(object)
        guard buffer.matches(submitted) else { throw CoreContentFailure.invalidTarget }
        let success = workspace.open(reference, position: position, command: submitted)
        if success { workspace.tasks.commandBuffer.acknowledge(submitted) }
        return .init(success: success, messageKey: workspace.messageKey)
    }
    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreContentFailure.invalidTarget }
        let bound = try CommandBinder.bind(syntax, registrations: CoreObjectOperation.allCases.map(\.registration))
        guard bound.steps.count == 1, let step = bound.steps.first, step.registration.contract.id == operation.rawValue else { throw CoreContentFailure.invalidTarget }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreObjectActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CoreObjectOperation.allCases.map { CoreObjectAction($0, workspace: workspace) }
    }
}
