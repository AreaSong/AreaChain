import ApplicationCore
import CoreContracts
import Domain
import Foundation

@MainActor final class CoreDocumentTableExportAction: BaseAction, CoreCommandAction {
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration {
        .init(contract: .init(id: id.rawValue, version: 1), syntax: .init(paths: [["content", "table-export"], ["正文", "导出表格"]],
            parameters: [.init(key: "target", type: .target, required: true, positional: true),
                         .init(key: "owner", type: .choice(["task", "record"]), required: true),
                         .init(key: "block", type: .text), .init(key: "table-index", type: .unsignedInteger),
                         .init(key: "name", type: .text, required: true)], input: .none, output: .none))
    }

    init(workspace: CoreWorkspaceSession) {
        self.workspace = workspace
        super.init(id: "content.table-export", titleKey: "content.table.csv.exportSaved", englishTitle: "Export Saved Table",
            chineseTitle: "导出已保存表格", commandNames: ["content table-export", "正文 导出表格"], category: .diary, recordsUndo: false)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, workspace.resourceDelivery?.isRetired == false, workspace.registry.action(for: id) === self,
              step.registration == registration else { throw CoreResourceDeliveryFailure.unavailable }
        let submission = workspace.tasks.commandBuffer.capture(source)
        guard workspace.tasks.commandBuffer.matches(submission) else { return .init(success: false, messageKey: "content.table.csv.changed") }
        let input = try CoreDocumentCommandInput(step)
        let document = try CoreDocumentCommandTarget(input, workspace: workspace).document
        let block = try input.tableOrBlock(in: document)
        guard workspace.tasks.commandBuffer.matches(submission) else { return .init(success: false, messageKey: "content.table.csv.changed") }
        return try send(document, block: block, name: input.csvName(), command: submission)
    }

    func invokeSaved(_ baseline: ContentDocument, seen: ContentBlock) -> CoreCommandResult {
        do {
            guard let workspace, workspace.resourceDelivery?.isRetired == false, workspace.registry.action(for: id) === self,
                  let saved = try workspace.objects.readObjectDocument(baseline.owner.object),
                  saved.document == baseline, saved.document.blocks.first(where: { $0.id == seen.id }) == seen else {
                throw CoreContentFailure.invalidTarget
            }
            return try send(saved.document, block: seen.id, name: "table-" + UUID().uuidString.lowercased() + ".csv", command: nil)
        } catch { return .init(success: false, messageKey: "content.table.csv.saveOrRefresh") }
    }

    private func send(_ document: ContentDocument, block: BodyBlockID, name: String, command: CoreCommandSubmission?) throws -> CoreCommandResult {
        guard let delivery = workspace?.resourceDelivery else { throw CoreResourceDeliveryFailure.unavailable }
        let table = try CoreDocumentOperations.table(block, in: document)
        let origin = CoreDocumentTableSource(owner: document.owner, version: document.version, block: block)
        do {
            _ = try delivery.beginTable(origin, table: table, filename: name, command: command)
            return .init(success: false, messageKey: delivery.messageKey)
        } catch CoreResourceDeliveryFailure.uncertain { return .init(success: false, messageKey: "image.delivery.uncertain") }
        catch { return .init(success: false, messageKey: "image.delivery.invalid") }
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreContentFailure.invalidTarget }
        let bound = try CommandBinder.bind(syntax, registrations: [registration])
        guard bound.steps.count == 1, let step = bound.steps.first else { throw CoreContentFailure.invalidTarget }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension CoreWorkspaceSession {
    func exportSavedTable(_ baseline: ContentDocument, seen: ContentBlock) {
        guard let action = registry.action(for: .init("content.table-export")) as? CoreDocumentTableExportAction else { return }
        tasks.reportFeedback(action.invokeSaved(baseline, seen: seen))
    }
}
