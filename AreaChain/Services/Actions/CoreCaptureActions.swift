import ApplicationCore
import CoreContracts
import Foundation

struct CoreCaptureActionInput {
    var target: CoreCaptureTarget?
    var regionText: String?
    var origin: CoreCaptureOrigin = .synthetic
    var directoryGeneration: UUID?
    var capture: UUID?
    var request: CommitRequestRef?
    var name: String?
    var notes: String?
    var listGeneration: UUID?
}

enum CoreCaptureOperation: String, CaseIterable {
    case display = "capture.display", window = "capture.window", region = "capture.region", ownWindow = "capture.own-window", cancel = "capture.cancel"
    case platformSources = "capture.platform-sources"
    case save = "capture.save", discard = "capture.discard", list = "capture.list", more = "capture.more", resolve = "capture.resolve", retry = "capture.retry"
    var command: String { String(rawValue.dropFirst(8)) }
    var chinese: String {
        switch self {
        case .platformSources: "系统来源"
        case .display: "屏幕"
        case .window: "窗口"
        case .region: "区域"
        case .ownWindow: "自有窗口"
        case .cancel: "取消"
        case .save: "保存"
        case .discard: "放弃"
        case .list: "待发布"
        case .more: "更多"
        case .resolve: "核对"
        case .retry: "重试"
        }
    }
    func registration(allowsPlatform: Bool) -> CommandRegistration {
        var parameters: [CommandParameter] = []
        if [.display, .window].contains(self) { parameters = [.init(key: "target", type: .text, required: true, positional: true)] }
        if self == .region { parameters = [.init(key: "rect", type: .text, required: true, positional: true)] }
        if [.display, .window, .region].contains(self) {
            parameters.append(.init(key: "source", type: .choice(allowsPlatform ? ["synthetic", "platform"] : ["synthetic"])))
        }
        if [.save, .discard].contains(self) { parameters = [.init(key: "capture", type: .text, positional: true)] }
        if self == .save { parameters += [.init(key: "name", type: .text), .init(key: "notes", type: .text)] }
        if [.resolve, .retry].contains(self) {
            parameters = [.init(key: "request", type: .text, required: true, positional: true), .init(key: "invocation", type: .text, required: true)]
        }
        return .init(contract: .init(id: rawValue, version: 1), syntax: .init(paths: [["capture", command], ["截图", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}

@MainActor final class CoreCaptureAction: BaseAction, CoreCommandAction {
    let operation: CoreCaptureOperation
    private weak var workspace: CoreWorkspaceSession?
    let registration: CommandRegistration
    init(_ operation: CoreCaptureOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        let contract = operation.registration(allowsPlatform: workspace.capture?.hasPlatformDirectory == true)
        registration = contract
        super.init(id: .init(operation.rawValue), titleKey: "capture.action." + operation.command,
            englishTitle: operation.command, chineseTitle: operation.chinese,
            commandNames: contract.syntax.paths.map { $0.joined(separator: " ") }, category: .attachment, recordsUndo: false)
    }
    private var activeWorkspace: CoreWorkspaceSession? {
        guard let workspace, let capture = workspace.capture, !capture.isRetired,
              workspace.registry.action(for: id) === self else { return nil }
        return workspace
    }
    func invoke(_ input: CoreCaptureActionInput = .init(), command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace = activeWorkspace, let capture = workspace.capture else { return .init(success: false, messageKey: "capture.unavailable") }
        do {
            switch operation {
            case .display, .window, .region:
                guard input.origin == .platform ? capture.hasPlatformDirectory : capture.hasSyntheticSource else {
                    throw CoreCaptureError.unavailable
                }
                let selected = try input.regionText.map { try Self.region($0, origin: input.origin, capture: capture) } ?? input.target
                guard let target = selected, target.mode.rawValue == operation.command else { throw CoreCaptureError.invalidTarget }
                try capture.capture(.init(target: target, origin: input.origin, directoryGeneration: input.directoryGeneration),
                    command: command, buffer: workspace.tasks.commandBuffer); workspace.revealResources()
            case .platformSources:
                try capture.loadPlatformSources(command: command, buffer: workspace.tasks.commandBuffer); workspace.revealResources()
            case .ownWindow:
                try capture.captureOwnWindow(command: command, buffer: workspace.tasks.commandBuffer); workspace.revealResources()
            case .cancel:
                guard capture.canCancel, input.capture == nil || input.capture == capture.cancelIdentity else {
                    throw CoreCaptureError.invalidTarget
                }
                capture.cancel(); return .init(success: true, messageKey: capture.messageKey)
            case .save:
                guard let id = input.capture ?? capture.session.active else { throw CoreCaptureError.invalidTarget }
                try capture.save(id, name: input.name, notes: input.notes, command: command,
                    buffer: workspace.tasks.commandBuffer, previewIntent: workspace.previewIntentID)
            case .discard:
                guard let id = input.capture ?? capture.session.active else { throw CoreCaptureError.invalidTarget }
                try capture.discard(id); return .init(success: true, messageKey: capture.messageKey)
            case .list:
                try capture.reload(command: command, buffer: workspace.tasks.commandBuffer); workspace.revealResources()
            case .more:
                try capture.reload(more: true, expectedGeneration: input.listGeneration, command: command, buffer: workspace.tasks.commandBuffer)
            case .resolve, .retry:
                guard let reference = input.request else { throw CoreCaptureError.invalidTarget }
                try capture.recover(reference, retry: operation == .retry, command: command,
                    buffer: workspace.tasks.commandBuffer, previewIntent: workspace.previewIntentID)
            }
            return .init(success: false, messageKey: capture.messageKey)
        } catch CoreCaptureError.controlHostNotReady { return .init(success: false, messageKey: "capture.controls.notReady") }
        catch CoreCaptureError.busy { return .init(success: false, messageKey: "capture.processing") }
        catch { return .init(success: false, messageKey: "capture.failed") }
    }
    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace = activeWorkspace, let capture = workspace.capture, step.registration == registration else {
            throw CoreCaptureError.unavailable
        }
        var fields: [String: String] = [:], input = CoreCaptureActionInput()
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreCaptureError.invalidTarget }
            switch values[0] {
            case .text(let text), .choice(let text): fields[key] = text
            default: throw CoreCaptureError.invalidTarget
            }
        }
        if let raw = fields["source"] {
            guard let origin = CoreCaptureOrigin(rawValue: raw), origin != .platform || capture.hasPlatformDirectory else {
                throw CoreCaptureError.invalidTarget
            }
            input.origin = origin
        }
        if let id = fields["target"].flatMap(UInt32.init) {
            let matches = capture.targets(for: input.origin).filter { target in
                switch target {
                case .display(let value): return operation == .display && value.id == id
                case .window(let value): return operation == .window && value.id == id
                case .region: return false
                }
            }
            guard matches.count == 1 else { throw CoreCaptureError.invalidTarget }; input.target = matches[0]
        }
        if let rect = fields["rect"] { input.regionText = rect }
        if let value = fields["capture"] { guard let id = UUID(uuidString: value) else { throw CoreCaptureError.invalidTarget }; input.capture = id }
        if let request = fields["request"], let invocation = fields["invocation"],
           let requestID = UUID(uuidString: request), let invocationID = UUID(uuidString: invocation) {
            input.request = .init(library: workspace.library, invocation: .init(rawValue: invocationID), request: .init(rawValue: requestID))
        }
        input.name = fields["name"]; input.notes = fields["notes"]
        let submitted = workspace.tasks.commandBuffer.capture(source), result = invoke(input, command: submitted)
        if result.success { workspace.tasks.commandBuffer.acknowledge(submitted) }; return result
    }
    private static func region(_ text: String, origin: CoreCaptureOrigin, capture: CoreCaptureWorkspace) throws -> CoreCaptureTarget {
        let tokens = text.split(separator: ",", omittingEmptySubsequences: false)
        guard tokens.count == 4 else { throw CoreCaptureError.invalidTarget }
        let values = try tokens.map { token -> Double in
            guard let value = Double(token), value.isFinite else { throw CoreCaptureError.invalidTarget }; return value
        }
        guard values[2] > 0, values[3] > 0 else { throw CoreCaptureError.invalidTarget }
        return capture.regionTarget(.init(x: values[0], y: values[1], width: values[2], height: values[3]), origin: origin)
    }
    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreCaptureError.invalidTarget }
        let bound = try CommandBinder.bind(syntax, registrations: [registration])
        guard bound.steps.count == 1, let step = bound.steps.first, step.registration.contract.id == operation.rawValue else {
            throw CoreCaptureError.invalidTarget
        }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreCaptureActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        guard let capture = workspace.capture else { return [] }
        return CoreCaptureOperation.allCases.filter { operation in
            switch operation {
            case .display, .window, .region: capture.hasSyntheticSource || capture.hasPlatformDirectory
            case .ownWindow: capture.hasOwnWindowSource
            case .platformSources: capture.hasPlatformDirectory
            case .save, .discard, .cancel: capture.canSample
            case .list, .more, .resolve, .retry: true
            }
        }.map { CoreCaptureAction($0, workspace: workspace) }
    }
}
