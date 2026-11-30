import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreResourceDeliveryOperation: String, CaseIterable {
    case copyOriginal, exportOriginal, copyReference, copyResult, exportResult, resolve, retry, cancel, abandon
    var path: [String] {
        switch self {
        case .copyOriginal: ["resource", "copy-original"]
        case .exportOriginal: ["resource", "export-original"]
        case .copyReference: ["resource", "copy-reference"]
        case .copyResult: ["image", "copy-result"]
        case .exportResult: ["image", "export-result"]
        default: ["delivery", rawValue]
        }
    }
    var chinese: String {
        switch self {
        case .copyOriginal: "复制原文件"
        case .exportOriginal: "导出原文件"
        case .copyReference: "复制固定引用"
        case .copyResult: "复制编辑结果"
        case .exportResult: "导出编辑结果"
        case .resolve: "核对交付"
        case .retry: "重试交付"
        case .cancel: "取消交付"
        case .abandon: "停止重试"
        }
    }
    var actionID: String { path.joined(separator: ".") }
    var isResult: Bool { self == .copyResult || self == .exportResult }
    var isExport: Bool { self == .exportOriginal || self == .exportResult }
    var registration: CommandRegistration {
        var fields: [CommandParameter] = []
        if [.copyOriginal, .exportOriginal, .copyReference].contains(self) {
            fields = [.init(key: "target", type: .target, positional: true), .init(key: "version", type: .text)]
        }
        if isResult {
            fields += [.init(key: "format", type: .choice(["png", "jpeg"])), .init(key: "quality", type: .text), .init(key: "background", type: .text)]
        }
        if isExport { fields += [.init(key: "name", type: .text, required: true)] }
        if [.resolve, .retry, .abandon].contains(self) { fields = [.init(key: "request", type: .text, required: true, positional: true)] }
        return .init(contract: .init(id: actionID, version: 1), syntax: .init(paths: [path, ["交付", chinese]],
            parameters: fields, input: .none, output: .none))
    }
}
struct CoreResourceDeliveryActionInput {
    var source: ContentVersionRef?
    var previewID: UUID?
    var witness: ResourceLifecycleWitness?
    var draftID: UUID?
    var encoding: ImageOutputEncoding = .png
    var name: String?
    var request: UUID?
    var tableOwner: DocumentOwner?
}

@MainActor final class CoreResourceDeliveryAction: BaseAction, CoreCommandAction {
    let operation: CoreResourceDeliveryOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }
    init(_ operation: CoreResourceDeliveryOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.actionID), titleKey: "image.delivery.action." + operation.rawValue,
            englishTitle: operation.path.joined(separator: " "), chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .attachment, recordsUndo: false)
    }
    func invoke(_ input: CoreResourceDeliveryActionInput = .init(), command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let delivery = workspace.resourceDelivery, !delivery.isRetired,
              workspace.registry.action(for: id) === self else { return .init(success: false, messageKey: "image.delivery.unavailable") }
        do {
            guard input.previewID == nil || input.previewID == workspace.resourcePreview?.id else { throw CoreResourceDeliveryFailure.changed }
            if operation == .cancel {
                if input.tableOwner != nil || input.request != nil {
                    guard let request = input.request, request == delivery.activeRequest else { throw CoreResourceDeliveryFailure.changed }
                }
                try qualifyRecovery(delivery.activeRequest, input: input, in: delivery)
                delivery.cancel(); return .init(success: true, messageKey: "image.delivery.cancelling")
            }
            guard !delivery.isBusy else { return .init(success: false, messageKey: "image.delivery.processing") }
            if operation == .abandon {
                guard let id = input.request else { throw CoreResourceDeliveryFailure.invalidInput }
                try qualifyRecovery(id, input: input, in: delivery)
                try delivery.abandonConflict(id)
                return .init(success: true, messageKey: delivery.messageKey)
            }
            if operation == .resolve || operation == .retry {
                guard let id = input.request else { throw CoreResourceDeliveryFailure.invalidInput }
                try qualifyRecovery(id, input: input, in: delivery)
                try delivery.recover(id, retry: operation == .retry, command: command)
            } else {
                let source: ContentVersionRef
                let definition: ImageEditDefinition?
                let witness: ResourceLifecycleWitness?
                if operation.isResult {
                    guard let draft = workspace.imageEdits?.activeDraft,
                          input.source == nil || input.source == draft.source, input.draftID == nil || input.draftID == draft.id else {
                        throw CoreResourceDeliveryFailure.changed
                    }
                    source = draft.source; definition = try draft.definition(); witness = .init(draft.baseline.metadata)
                } else {
                    guard let fixed = input.source ?? workspace.resourcePreview?.read?.content.reference else { throw CoreResourceDeliveryFailure.invalidInput }
                    source = fixed; definition = nil
                    if let known = input.witness { witness = known }
                    else if let preview = workspace.resourcePreview, preview.reference.object == fixed.object {
                        guard preview.inspection == nil else { throw CoreResourceDeliveryFailure.unavailable }
                        witness = preview.read.map { .init($0.snapshot.metadata) }
                    } else { witness = nil }
                }
                if operation.isExport, input.name == nil { throw CoreResourceDeliveryFailure.invalidInput }
                try delivery.begin(source: source, definition: definition, encoding: input.encoding,
                    filename: operation.isExport ? input.name : nil, reference: operation == .copyReference, command: command, expected: witness)
            }
            return .init(success: false, messageKey: delivery.messageKey)
        } catch CoreResourceDeliveryFailure.uncertain { return .init(success: false, messageKey: "image.delivery.uncertain") }
        catch { return .init(success: false, messageKey: "image.delivery.invalid") }
    }

    private func qualifyRecovery(_ id: UUID?, input: CoreResourceDeliveryActionInput, in delivery: CoreResourceDeliverySession) throws {
        if let owner = input.tableOwner {
            guard input.previewID == nil, input.draftID == nil, input.source == nil,
                  delivery.items.first(where: { $0.id == id })?.tableSource?.owner == owner else { throw CoreResourceDeliveryFailure.changed }
        } else if input.previewID != nil || input.draftID != nil || input.source != nil {
            guard let source = delivery.items.first(where: { $0.id == id })?.source,
                  input.source == nil || input.source == source else { throw CoreResourceDeliveryFailure.changed }
        }
    }
    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, workspace.resourceDelivery?.isRetired == false, workspace.registry.action(for: id) === self,
              step.registration == registration else { throw CoreResourceDeliveryFailure.unavailable }
        var input = CoreResourceDeliveryActionInput(), fields: [String: String] = [:]
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreResourceDeliveryFailure.invalidInput }
            switch values[0] {
            case .text(let value), .choice(let value): fields[key] = value
            case .target(let word):
                let object = try workspace.objectTarget(word, owner: "resource")
                if let target = try workspace.resources?.readTarget(.reference(object)) {
                    input.source = target.content.reference; input.witness = .init(target.metadata)
                }
            default: throw CoreResourceDeliveryFailure.invalidInput
            }
        }
        if let raw = fields["version"] {
            guard let revision = UUID(uuidString: raw), let object = input.source?.object ?? workspace.resourcePreview?.read?.content.reference.object else {
                throw CoreResourceDeliveryFailure.invalidInput
            }
            input.source = .init(object: object, contentRevision: .init(rawValue: revision))
        }
        if operation.isResult {
            input.encoding = try CoreImageOutputParameters.encoding(format: fields["format"], quality: fields["quality"], background: fields["background"])
        }
        if let raw = fields["request"] {
            guard let id = UUID(uuidString: raw) else { throw CoreResourceDeliveryFailure.invalidInput }; input.request = id
        }
        input.name = fields["name"]
        let command = workspace.tasks.commandBuffer.capture(source), result = invoke(input, command: command)
        if result.success { workspace.tasks.commandBuffer.acknowledge(command) }; return result
    }
    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreResourceDeliveryFailure.invalidInput }
        let bound = try CommandBinder.bind(syntax, registrations: [registration])
        guard bound.steps.count == 1, let step = bound.steps.first else { throw CoreResourceDeliveryFailure.invalidInput }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreResourceDeliveryActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CoreResourceDeliveryOperation.allCases.map { CoreResourceDeliveryAction($0, workspace: workspace) } +
            [CoreDocumentTableExportAction(workspace: workspace)]
    }
}
extension CoreWorkspaceSession {
    @discardableResult func invokeResourceDelivery(_ operation: CoreResourceDeliveryOperation, input: CoreResourceDeliveryActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.actionID)) as? CoreResourceDeliveryAction else { return false }
        let result = action.invoke(input); tasks.reportFeedback(result.messageKey); return result.success
    }
}
