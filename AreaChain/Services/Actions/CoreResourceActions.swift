import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreResourceActionInput {
    var target: ObjectRef?
    var reference: ContentReference?
    var fields: [String: String] = [:]
    var page = 1
    var previewID: UUID?
    var imageGallery: CoreResourceImageGallery?
    var lifecycleSnapshot: ResourceSnapshot?
    var inspection: ObjectRevisionRef?
    var afterPresentingInspection: (() -> Void)?
    var generation: UUID?
    var draftGeneration: UUID?
}

enum CoreResourceOperation: String, CaseIterable {
    case importFile = "resource.import", update = "resource.update", edit = "resource.edit", open = "resource.open"
    case source = "resource.source", refresh = "resource.refresh", more = "resource.more"
    case resolve = "resource.resolve", retry = "resource.retry", abandon = "resource.abandon"
    case draftNew = "resource.draft-new", draftSave = "resource.draft-save", draftDiscard = "resource.draft-discard"
    case recycle = "resource.recycle", restore = "resource.restore", inspect = "resource.inspect-recycled"
    case listActive = "resource.list-active", listRecycled = "resource.list-recycled", recycledMore = "resource.recycled-more"

    var needsRecycling: Bool { [.recycle, .restore, .inspect, .listActive, .listRecycled, .recycledMore].contains(self) }

    var command: String { String(rawValue.dropFirst("resource.".count)) }
    var chinese: String {
        switch self {
        case .importFile: "导入"
        case .update: "更新"
        case .edit: "编辑"
        case .open: "打开"
        case .source: "选择文件"
        case .refresh: "刷新"
        case .more: "更多"
        case .resolve: "核对结果"
        case .retry: "重试"
        case .abandon: "放弃未提交请求"
        case .draftNew: "新建草稿"
        case .draftSave: "保存草稿"
        case .draftDiscard: "放弃草稿"
        case .recycle: "回收"
        case .restore: "恢复"
        case .inspect: "检查回收资源"
        case .listActive: "活动资源"
        case .listRecycled: "已回收"
        case .recycledMore: "更多回收资源"
        }
    }
    var registration: CommandRegistration {
        var parameters: [CommandParameter] = []
        if [.update, .edit, .open, .resolve, .retry, .abandon, .recycle, .restore, .inspect].contains(self) {
            parameters.append(.init(key: "target", type: .target, required: true, positional: true))
        }
        if [.source, .draftSave, .draftDiscard].contains(self) {
            parameters.append(.init(key: "target", type: .target, positional: true))
        }
        if [.importFile, .update, .source].contains(self) {
            parameters.append(.init(key: "source", type: .text, required: self == .importFile))
        }
        if [.importFile, .update].contains(self) {
            parameters += [.init(key: "name", type: .text), .init(key: "notes", type: .text), .init(key: "private", type: .boolean)]
        }
        if self == .open || self == .inspect { parameters += [.init(key: "version", type: .text), .init(key: "page", type: .text)] }
        return .init(contract: .init(id: rawValue, version: 1), syntax: .init(
            paths: [["resource", command], ["资源", chinese]], parameters: parameters, input: .none, output: .none))
    }
}

/// 命令和页面共用此实例；异步开始只报告处理中，提交回执才消费原输入。
@MainActor final class CoreResourceAction: BaseAction, CoreCommandAction {
    let operation: CoreResourceOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }
    init(_ operation: CoreResourceOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.rawValue), titleKey: "resources.action." + operation.command,
            englishTitle: operation.command, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .attachment, recordsUndo: false)
    }

    func invoke(_ input: CoreResourceActionInput = .init(), command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let resources = workspace.resources, workspace.registry.action(for: id) === self else {
            return result(false, "resources.unavailable")
        }
        do {
            guard input.generation.map({ $0 == resources.listGeneration }) ?? true else { throw CoreResourceFailure.invalidInput }
            guard workspace.resourceWork == nil else { return result(false, "resources.processing") }
            switch operation {
            case .listActive:
                resources.showActiveList(); workspace.revealResources(); return result(resources.refresh(), resources.messageKey)
            case .listRecycled, .recycledMore:
                let success = resources.listRecycled(more: operation == .recycledMore)
                if success { workspace.revealResources() }
                return result(success, resources.messageKey)
            case .inspect: return try inspect(input, workspace: workspace, command: command)
            case .recycle, .restore: break
            case .refresh: return result(resources.refresh(), resources.messageKey)
            case .more: return result(resources.loadMore(), resources.messageKey)
            case .draftNew:
                resources.showCreator(); workspace.revealResources(); return result(true, "core.tasks.ready")
            case .edit:
                let success = input.target.map { resources.open($0) } ?? false
                if success { workspace.revealResources() }
                return result(success, resources.messageKey)
            case .abandon:
                return result(input.target.map(resources.abandonPending) ?? false, resources.messageKey)
            case .draftDiscard:
                let success = try discard(input, resources: resources, command: command)
                return result(success, resources.messageKey)
            case .source:
                try selectSource(input, workspace: workspace, resources: resources)
                return result(true, "resources.source.ready")
            case .open:
                if let previewID = input.previewID, workspace.resourcePreview?.id != previewID {
                    return result(false, "resources.invalid")
                }
                if let gallery = input.imageGallery { try workspace.validateImageGallery(gallery) }
                guard let reference = input.reference ?? input.target.map(ContentReference.current) else { throw CoreResourceFailure.invalidInput }
                let sameObject = workspace.resourcePreview?.reference.object == reference.object
                let source = sameObject ? (input.previewID == nil ? workspace.ordinaryResourceSearchSource :
                    workspace.resourcePreviewSearchSource) : nil
                if let source, workspace.searchSession(for: source) == nil { return result(false, "content.search.stale") }
                workspace.startResourcePreview(reference, page: input.page, command: command, searchSource: source,
                    imageGallery: input.imageGallery)
                return result(false, "resources.processing")
            case .importFile, .update:
                try prepare(input, workspace: workspace, resources: resources)
            case .draftSave, .resolve, .retry: break
            }
            let draft = input.target.flatMap { resources.drafts[$0] }
            let operation = self.operation
            let save: CoreResourceSaveOperation?
            if [.resolve, .retry].contains(operation) { save = nil }
            else if [.recycle, .restore].contains(operation) {
                guard let snapshot = input.lifecycleSnapshot else { throw CoreResourceFailure.invalidInput }
                save = try resources.beginLifecycle(snapshot, recycled: operation == .recycle, command: command)
            }
            else if let draft { save = try resources.beginSave(draft, command: command) }
            else { save = try resources.beginSaveCreator(command: command) }
            workspace.resourceWork = Task { [weak workspace] in
                let success: Bool
                switch operation {
                case .resolve: success = await input.target.mapAsync { await resources.resolve($0) }
                case .retry: success = await input.target.mapAsync { await resources.retry($0) }
                default:
                    if let save { success = await resources.finishSave(save) }
                    else { success = false }
                }
                guard let workspace else { return }
                workspace.resourceWork = nil
                workspace.tasks.reportFeedback(resources.messageKey)
                if success, [.resolve, .retry].contains(operation), let command { resources.commandBuffer.acknowledge(command) }
            }
            return result(false, "resources.processing")
        } catch CoreResourceFailure.unresolvedRequest { return result(false, "core.tasks.uncertain") }
        catch CoreResourceFailure.dirtyDraft { return result(false, "content.draft.commandBlocked") }
        catch ResourceValidation.unavailableLifecycle { return result(false, "resources.preview.unavailable") }
        catch { return result(false, "resources.invalid") }
    }

    private func inspect(_ input: CoreResourceActionInput, workspace: CoreWorkspaceSession, command: CoreCommandSubmission?) throws
        -> CoreCommandResult {
        if let previewID = input.previewID, workspace.resourcePreview?.id != previewID {
            return result(false, "resources.invalid")
        }
        guard let expected = input.inspection ?? input.lifecycleSnapshot?.metadata.reference else { throw CoreResourceFailure.invalidInput }
        let afterPresenting = input.afterPresentingInspection
            ?? workspace.continueTrashResourceInspection(expected, fixed: input.reference, previewID: input.previewID)
        workspace.startResourcePreview(input.reference ?? .current(expected.object), page: input.page, command: command,
            inspection: expected, afterPresentingInspection: afterPresenting)
        return result(false, "resources.processing")
    }

    private func discard(_ input: CoreResourceActionInput, resources: CoreResourceSession, command: CoreCommandSubmission?) throws -> Bool {
        if input.target == nil, resources.creatorIsHeld, command == nil,
           input.draftGeneration != resources.creator.generation { throw CoreResourceFailure.invalidInput }
        if let target = input.target, resources.heldDrafts.contains(target), command == nil,
           input.draftGeneration != resources.drafts[target]?.generation { throw CoreResourceFailure.invalidInput }
        let success = input.target.map(resources.discard) ?? resources.discardCreator()
        return success
    }

    private func prepare(_ input: CoreResourceActionInput, workspace: CoreWorkspaceSession, resources: CoreResourceSession) throws {
        if operation == .importFile {
            guard !resources.creator.isDirty else { throw CoreResourceFailure.dirtyDraft }
            try selectSource(input, workspace: workspace, resources: resources)
            if let name = input.fields["name"] { resources.creator.name = name }
            if let notes = input.fields["notes"] { resources.creator.notes = notes }
        } else {
            guard let object = input.target, !resources.isDirty(object), resources.open(object), let draft = resources.drafts[object] else {
                throw CoreResourceFailure.dirtyDraft
            }
            if input.fields["source"] != nil { try selectSource(input, workspace: workspace, resources: resources) }
            if let name = input.fields["name"] { draft.name = name }
            if let notes = input.fields["notes"] { draft.notes = notes }
        }
    }

    private func selectSource(_ input: CoreResourceActionInput, workspace: CoreWorkspaceSession, resources: CoreResourceSession) throws {
        guard let reader = workspace.resourceSourceReader, input.target != nil || !resources.creatorIsHeld else { throw CoreResourceFailure.invalidInput }
        let url: URL
        if let path = input.fields["source"] {
            guard path.hasPrefix("/") else { throw CoreResourceFailure.invalidInput }
            url = URL(fileURLWithPath: path)
        } else {
            let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
            panel.directoryURL = reader.root
            guard panel.runModal() == .OK, let selected = panel.url else { throw CancellationError() }
            url = selected
        }
        let source = CoreResourceImportSource(try reader.open(url))
        if let object = input.target {
            guard let draft = resources.drafts[object], !resources.heldDrafts.contains(object) else { throw CoreResourceFailure.invalidInput }
            draft.source = source
        } else {
            resources.creator.source = source
            if resources.creator.name.isEmpty { resources.creator.name = source.filename }
        }
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, let resources = workspace.resources else { throw CoreResourceFailure.invalidInput }
        var input = CoreResourceActionInput()
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreResourceFailure.invalidInput }
            switch values[0] {
            case .text(let value): input.fields[key] = value
            case .boolean(let value): guard !value else { throw ResourceValidation.unsupportedProtection }
            case .target(let word):
                if [.recycle, .restore, .inspect].contains(operation) {
                    let lookup = try resourceLifecycleLookup(word, library: resources.library)
                    let item = try operation == .recycle ? resources.readTarget(lookup) : resources.readRecycled(lookup)
                    input.lifecycleSnapshot = item; input.target = item.metadata.reference.object
                } else {
                    input.target = try workspace.resourceTarget(word, pending: [.resolve, .retry, .abandon].contains(operation),
                        draft: [.source, .draftSave, .draftDiscard].contains(operation))
                }
            default: throw CoreResourceFailure.invalidInput
            }
        }
        if [.source, .draftSave, .draftDiscard].contains(operation), step.parameters["target"] == nil { input.target = resources.editing }
        if let version = input.fields["version"] {
            guard let object = input.target, let id = UUID(uuidString: version) else { throw CoreResourceFailure.invalidInput }
            input.reference = .fixed(.init(object: object, contentRevision: .init(rawValue: id)))
        }
        if let page = input.fields["page"] {
            guard let number = Int(page), number > 0 else { throw CoreResourceFailure.invalidInput }; input.page = number
        }
        let submitted = resources.commandBuffer.capture(source)
        let output = invoke(input, command: submitted)
        if output.success { resources.commandBuffer.acknowledge(submitted) }
        return output
    }

    private func resourceLifecycleLookup(_ word: CommandWord, library: LibraryID) throws -> ResourceTargetLookup {
        switch try CommandTargetResolver.classify(word, in: .init(library: library)) {
        case .lookup(.name(let name)): return .name(name)
        case .lookup(.definition(let reference)): return .reference(reference)
        default: throw CoreResourceFailure.invalidInput
        }
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreResourceFailure.invalidInput }
        let bound = try CommandBinder.bind(syntax, registrations: CoreResourceOperation.allCases.map(\.registration))
        guard bound.steps.count == 1, let step = bound.steps.first, step.registration.contract.id == operation.rawValue else { throw CoreResourceFailure.invalidInput }
        let output = try performCommand(step, source: arguments.rawInput)
        guard output.success else { throw ActionExecutionError.executionFailed(output.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(output.messageKey), locale: .current))
    }
    private func result(_ success: Bool, _ key: String) -> CoreCommandResult { .init(success: success, messageKey: key) }
}

extension StandardActionCatalog {
    static func coreResourceActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CoreResourceOperation.allCases.filter {
            (!$0.needsRecycling || workspace.resources?.supportsRecycling == true) &&
                (workspace.resourceSourceReader != nil || ![.source, .importFile, .draftNew].contains($0))
        }.map { CoreResourceAction($0, workspace: workspace) }
    }
}

private extension Optional where Wrapped == ObjectRef {
    @MainActor func mapAsync(_ action: (ObjectRef) async -> Bool) async -> Bool {
        guard let value = self else { return false }; return await action(value)
    }
}
