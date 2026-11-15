import ApplicationCore
import CoreContracts
import CoreGraphics
import Foundation

enum CoreResourceImageViewOperation: String, CaseIterable {
    case fit, actual, zoom, pan, rotate, previous, next
    var chinese: String {
        switch self {
        case .fit: "适应"
        case .actual: "原始尺寸"
        case .zoom: "缩放"
        case .pan: "平移"
        case .rotate: "旋转查看"
        case .previous: "上一张"
        case .next: "下一张"
        }
    }
    var actionID: String { "viewer." + rawValue }
    var registration: CommandRegistration {
        var parameters: [CommandParameter] = []
        if self == .zoom { parameters = [.init(key: "factor", type: .text, required: true, positional: true)] }
        if self == .pan { parameters = [.init(key: "x", type: .text, required: true), .init(key: "y", type: .text, required: true)] }
        return .init(contract: .init(id: actionID, version: 1), syntax: .init(
            paths: [["viewer", rawValue], ["看图", chinese]], parameters: parameters, input: .none, output: .none))
    }
}

struct CoreResourceImageViewInput {
    var previewID: UUID?
    var source: ContentVersionRef?
    var galleryID: UUID?
    var factor: CGFloat = 1
    var anchor: CGPoint?
    var delta: CGSize = .zero
}

@MainActor final class CoreResourceImageViewAction: BaseAction, CoreCommandAction {
    let operation: CoreResourceImageViewOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }
    init(_ operation: CoreResourceImageViewOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.actionID), titleKey: "image.viewer." + operation.rawValue,
            englishTitle: operation.rawValue, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .attachment, recordsUndo: false)
    }
    func invoke(_ input: CoreResourceImageViewInput = .init(), command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let presentation = workspace.resourcePreview,
              let read = presentation.read, read.content.mediaType.hasPrefix("image/"),
              workspace.imageViewer.previewID == presentation.id else { return .init(success: false, messageKey: "image.viewer.unavailable") }
        guard input.previewID == nil || input.previewID == presentation.id,
              input.source == nil || input.source == read.content.reference,
              input.galleryID == nil || input.galleryID == workspace.imageViewer.gallery?.id else {
            return .init(success: false, messageKey: "image.viewer.stale")
        }
        if operation == .next || operation == .previous {
            return workspace.navigateImage(direction: operation == .next ? 1 : -1, command: command)
        }
        do {
            try workspace.imageViewer.transform(operation, amount: input.factor, point: input.anchor, delta: input.delta)
            if let command { workspace.completeImageViewCommand(command) }
            return .init(success: true, messageKey: workspace.imageViewer.messageKey)
        } catch { return .init(success: false, messageKey: workspace.imageViewer.messageKey) }
    }
    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace else { throw CoreResourceFailure.invalidInput }
        var values: [String: CGFloat] = [:]
        for (key, items) in step.parameters {
            guard items.count == 1, case .text(let text) = items[0], let value = Double(text), value.isFinite else {
                throw CoreResourceFailure.invalidInput
            }
            values[key] = CGFloat(value)
        }
        if let factor = values["factor"], factor <= 0 { throw CoreResourceFailure.invalidInput }
        return invoke(.init(factor: values["factor"] ?? 1, delta: .init(width: values["x"] ?? 0, height: values["y"] ?? 0)),
            command: workspace.tasks.commandBuffer.capture(source))
    }
    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreResourceFailure.invalidInput }
        let bound = try CommandBinder.bind(syntax, registrations: [registration])
        guard bound.steps.count == 1, let step = bound.steps.first else { throw CoreResourceFailure.invalidInput }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreResourceImageViewActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CoreResourceImageViewOperation.allCases.map { CoreResourceImageViewAction($0, workspace: workspace) }
    }
}
