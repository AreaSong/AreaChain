import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreImageEditActionInput {
    var source: ContentVersionRef?
    var operation: ImageEditOperation?
    var request: CommitRequestRef?
    var storedDraft: ImageEditDraftRef?
    var format: ImageOutputEncoding?
    var name: String?
    var previewID: UUID?
    var draftID: UUID?
    var listGeneration: UUID?
}

enum CoreImageEditOperation: String, CaseIterable {
    case open = "image.open", crop = "image.crop", rotate = "image.rotate", text = "image.text", arrow = "image.arrow", redact = "image.redact"
    case undo = "image.undo", redo = "image.redo", preview = "image.preview", discard = "image.discard", close = "image.close"
    case saveNewVersion = "image.save-new-version", saveCopy = "image.save-copy", list = "image.list", more = "image.more"
    case saveDraft = "image.save-draft", drafts = "image.drafts", moreDrafts = "image.more-drafts"
    case restoreDraft = "image.restore-draft", restoreCommand = "image.restore-command"
    case adoptOutput = "image.adopt-output"
    case resolve = "image.resolve", retry = "image.retry", origin = "image.origin"
    var command: String { String(rawValue.dropFirst(6)) }
    var chinese: String {
        switch self {
        case .open: "编辑"
        case .crop: "裁剪"
        case .rotate: "旋转"
        case .text: "文字"
        case .arrow: "箭头"
        case .redact: "遮挡"
        case .undo: "撤销"
        case .redo: "重做"
        case .preview: "预览"
        case .discard: "放弃"
        case .close: "关闭"
        case .saveNewVersion: "保存新版本"
        case .saveCopy: "另存副本"
        case .list: "恢复列表"
        case .more: "更多"
        case .resolve: "核对"
        case .retry: "重试"
        case .origin: "来源"
        case .adoptOutput: "采用已保存基线"
        case .saveDraft: "保存编辑草稿"
        case .drafts: "编辑草稿列表"
        case .moreDrafts: "更多编辑草稿"
        case .restoreDraft: "恢复编辑草稿"
        case .restoreCommand: "恢复命令原文"
        }
    }
    var registration: CommandRegistration {
        var fields: [CommandParameter] = []
        if [.open, .origin].contains(self) { fields = [.init(key: "target", type: .target, positional: true), .init(key: "version", type: .text)] }
        if [.crop, .text, .redact].contains(self) { fields += [.init(key: "rect", type: .text, required: true)] }
        if [.text, .arrow, .redact].contains(self) { fields += [.init(key: "color", type: .text, required: true)] }
        if self == .text { fields += [.init(key: "text", type: .text, required: true), .init(key: "font", type: .text, required: true),
            .init(key: "size", type: .text, required: true)] }
        if self == .arrow { fields += [.init(key: "points", type: .text, required: true), .init(key: "stroke", type: .text, required: true),
            .init(key: "head", type: .text, required: true)] }
        if [.saveCopy, .saveNewVersion].contains(self) {
            fields += [.init(key: "format", type: .choice(["png", "jpeg"])), .init(key: "quality", type: .text), .init(key: "background", type: .text)]
        }
        if self == .saveCopy { fields += [.init(key: "name", type: .text, required: true)] }
        if [.resolve, .retry, .adoptOutput].contains(self) {
            fields = [.init(key: "request", type: .text, required: true, positional: true), .init(key: "invocation", type: .text, required: true)]
        }
        if self == .restoreDraft { fields = [.init(key: "draft", type: .text, required: true, positional: true)] }
        var paths = [["image", command], ["图片", chinese]]
        if self == .saveNewVersion { paths += [["image", "save"], ["图片", "保存"]] }
        return .init(contract: .init(id: rawValue, version: 1), syntax: .init(paths: paths,
            parameters: fields, input: .none, output: .none))
    }
}

@MainActor final class CoreImageEditAction: BaseAction, CoreCommandAction {
    let operation: CoreImageEditOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }
    init(_ operation: CoreImageEditOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.rawValue), titleKey: "image.action." + operation.command,
            englishTitle: operation.command, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .attachment, recordsUndo: false)
    }
    func invoke(_ input: CoreImageEditActionInput = .init(), command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let images = workspace.imageEdits, !images.isRetired, workspace.registry.action(for: id) === self else {
            return .init(success: false, messageKey: "image.edit.unavailable")
        }
        do {
            if let preview = input.previewID, workspace.resourcePreview?.id != preview { throw CoreImageEditSessionFailure.invalidInput }
            if let draft = input.draftID, images.activeDraft?.id != draft { throw CoreImageEditSessionFailure.invalidInput }
            if workspace.resourcePreview?.isReadOnly == true,
               [.crop, .text, .arrow, .redact, .rotate, .undo, .redo, .preview, .saveCopy, .saveNewVersion, .adoptOutput].contains(operation) {
                throw ResourceValidation.unavailableLifecycle
            }
            switch operation {
            case .open, .origin:
                guard let source = input.source ?? workspace.resourcePreview?.read?.content.reference else { throw CoreImageEditSessionFailure.invalidInput }
                if operation == .open {
                    if let preview = workspace.resourcePreview, preview.reference.object == source.object {
                        guard !preview.isReadOnly else { throw ResourceValidation.unavailableLifecycle }
                        if let metadata = preview.read?.snapshot.metadata { try workspace.resources?.requireActive(.init(metadata)) }
                    }
                    try images.open(source, command: command)
                }
                else { try images.showOrigin(source, command: command) }
            case .crop, .text, .arrow, .redact:
                guard let edit = input.operation else { throw CoreImageEditSessionFailure.invalidInput }; try images.append(edit)
                return .init(success: true, messageKey: images.messageKey)
            case .rotate: try images.append(.rotateClockwise90); return .init(success: true, messageKey: images.messageKey)
            case .undo: try images.undo(); return .init(success: true, messageKey: images.messageKey)
            case .redo: try images.redo(); return .init(success: true, messageKey: images.messageKey)
            case .preview: try images.preview(command: command)
            case .saveCopy, .saveNewVersion:
                let format = input.format ?? .png
                try images.save(mode: operation == .saveCopy ? .copy : .newVersion, format: format, name: input.name, command: command)
            case .discard: try images.discardSelected()
            case .saveDraft: try images.persistDraft(command: command)
            case .drafts, .moreDrafts:
                try images.listDrafts(more: operation == .moreDrafts, expectedGeneration: input.listGeneration, command: command)
            case .restoreDraft:
                guard let stored = input.storedDraft else { throw CoreImageEditSessionFailure.invalidInput }
                try images.restoreDraft(stored, command: command)
            case .restoreCommand:
                try images.restoreCommand(replacing: command); return .init(success: false, messageKey: "image.edit.command.restored")
            case .close: images.closeEditor(); return .init(success: true, messageKey: "image.edit.ready")
            case .list, .more: try images.listSaved(more: operation == .more, expectedGeneration: input.listGeneration, command: command)
            case .adoptOutput:
                guard let request = input.request else { throw CoreImageEditSessionFailure.invalidInput }
                try images.adoptOutput(request, command: command)
            case .resolve, .retry:
                guard let request = input.request else { throw CoreImageEditSessionFailure.invalidInput }
                try images.recover(request, retry: operation == .retry, command: command)
            }
            return .init(success: false, messageKey: images.messageKey)
        } catch CoreImageEditSessionFailure.conflictingDraft { return .init(success: false, messageKey: "content.draft.commandBlocked") }
        catch CoreImageEditSessionFailure.pending { return .init(success: false, messageKey: "image.edit.uncertain") }
        catch CoreImageEditSessionFailure.busy { return .init(success: false, messageKey: "image.edit.processing") }
        catch { return .init(success: false, messageKey: "image.edit.invalid") }
    }
    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, let images = workspace.imageEdits, !images.isRetired,
              workspace.registry.action(for: id) === self, step.registration == registration else { throw CoreImageEditSessionFailure.invalidInput }
        var input = CoreImageEditActionInput(), fields: [String: String] = [:]
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreImageEditSessionFailure.invalidInput }
            switch values[0] {
            case .text(let value), .choice(let value): fields[key] = value
            case .target(let word):
                let object = try workspace.objectTarget(word, owner: "resource")
                let found = try workspace.resources?.readTarget(.reference(object))
                input.source = found?.content.reference
            default: throw CoreImageEditSessionFailure.invalidInput
            }
        }
        if let version = fields["version"] {
            guard let revision = UUID(uuidString: version), let object = input.source?.object ?? workspace.resourcePreview?.reference.object else {
                throw CoreImageEditSessionFailure.invalidInput
            }
            input.source = .init(object: object, contentRevision: .init(rawValue: revision))
        }
        if [.saveCopy, .saveNewVersion].contains(operation) {
            input.format = try CoreImageOutputParameters.encoding(format: fields["format"], quality: fields["quality"], background: fields["background"])
        }
        input.name = fields["name"]
        if let raw = fields["draft"] {
            guard let id = UUID(uuidString: raw) else { throw CoreImageEditSessionFailure.invalidInput }
            input.storedDraft = .init(library: workspace.library, draft: .init(rawValue: id))
        }
        if [.crop, .text, .arrow, .redact].contains(operation) { input.operation = try CoreImageEditCommandParameters.operation(operation, fields: fields) }
        if let request = fields["request"], let invocation = fields["invocation"] {
            guard let request = UUID(uuidString: request), let invocation = UUID(uuidString: invocation) else { throw CoreImageEditSessionFailure.invalidInput }
            input.request = .init(library: workspace.library, invocation: .init(rawValue: invocation), request: .init(rawValue: request))
        }
        let command = images.commandBuffer.capture(source), result = invoke(input, command: command)
        if result.success { images.commandBuffer.acknowledge(command) }; return result
    }
    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreImageEditSessionFailure.invalidInput }
        let bound = try CommandBinder.bind(syntax, registrations: CoreImageEditOperation.allCases.map(\.registration))
        guard bound.steps.count == 1, let step = bound.steps.first, step.registration.contract.id == operation.rawValue else {
            throw CoreImageEditSessionFailure.invalidInput
        }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreImageEditActions(workspace: CoreWorkspaceSession) -> [BaseAction] { CoreImageEditOperation.allCases.map { CoreImageEditAction($0, workspace: workspace) } }
}
