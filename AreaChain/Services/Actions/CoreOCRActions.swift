import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreOCRActionInput {
    var sources: [ContentVersionRef] = []
    var pages: CoreOCRPageSelection = .all
    var job: OCRJobRef?
    var ordinal: Int?
    var text: String?
    var configuration: OCRConfiguration?
    var previewID: UUID?
    var expectedJob: OCRJobRef?
    var expectedOrdinal: Int?
    var listSource: CoreOCRListSource?
    var selectionSource: CoreOCRSelectionSource?
}

enum CoreOCROperation: String, CaseIterable {
    case recognize = "ocr.recognize", results = "ocr.results", more = "ocr.more", open = "ocr.open"
    case resume = "ocr.resume", cancel = "ocr.cancel", revise = "ocr.revise", discard = "ocr.discard"
    case resolve = "ocr.resolve", retry = "ocr.retry", copy = "ocr.copy", page = "ocr.page"
    var command: String { String(rawValue.dropFirst(4)) }
    var chinese: String {
        switch self {
        case .recognize: "识别"
        case .results: "结果"
        case .more: "更多"
        case .open: "打开"
        case .resume: "继续"
        case .cancel: "取消"
        case .revise: "修订"
        case .discard: "放弃修订"
        case .resolve: "核对"
        case .retry: "重试"
        case .copy: "复制"
        case .page: "页面"
        }
    }
    var registration: CommandRegistration {
        var parameters: [CommandParameter] = []
        if self == .recognize {
            parameters = [.init(key: "source", type: .target, multiple: true, required: true, positional: true),
                .init(key: "pages", type: .text), .init(key: "languages", type: .text), .init(key: "version", type: .text)]
        } else if self == .results {
            parameters = [.init(key: "source", type: .target, required: true, positional: true), .init(key: "version", type: .text)]
        } else if ![.cancel, .more].contains(self) {
            parameters = [.init(key: "job", type: .text, positional: true)]
        }
        if [.page, .revise, .discard, .copy].contains(self) { parameters.append(.init(key: "page", type: .unsignedInteger)) }
        if self == .revise { parameters.append(.init(key: "text", type: .text)) }
        return .init(contract: .init(id: rawValue, version: 1), syntax: .init(paths: [["ocr", command], ["识别", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}

@MainActor final class CoreOCRAction: BaseAction, CoreCommandAction {
    let operation: CoreOCROperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }
    init(_ operation: CoreOCROperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.rawValue), titleKey: "ocr.action." + operation.command,
            englishTitle: operation.command, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .attachment, recordsUndo: false)
    }
    func invoke(_ input: CoreOCRActionInput = .init(), command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let ocr = workspace.ocr, !ocr.isRetired, workspace.registry.action(for: id) === self else {
            return .init(success: false, messageKey: "ocr.unavailable")
        }
        do {
            if let id = input.previewID, workspace.resourcePreview?.id != id { throw CoreOCRSessionError.invalidInput }
            if let job = input.expectedJob, ocr.selected != job { throw CoreOCRSessionError.invalidInput }
            if let ordinal = input.expectedOrdinal, ocr.selectedOrdinal != ordinal { throw CoreOCRSessionError.invalidInput }
            if let list = input.listSource, list != ocr.listSource { throw CoreOCRSessionError.invalidInput }
            if let selection = input.selectionSource, selection != ocr.selectionSource { throw CoreOCRSessionError.invalidInput }
            let job = input.job ?? ocr.selected
            let ordinal = input.ordinal ?? ocr.selectedOrdinal
            switch operation {
            case .recognize:
                let preview = input.previewID == nil ? nil : workspace.resourcePreview
                guard preview?.isReadOnly != true else { throw CoreOCRSessionError.invalidInput }
                try ocr.start(sources: input.sources, pages: input.pages, configuration: try input.configuration ?? Self.configuration(),
                    command: command, expectedSource: preview?.read.map { .init($0.snapshot.metadata) })
            case .results, .more:
                guard let source = input.sources.first ?? ocr.visibleSource else { throw CoreOCRSessionError.invalidInput }
                try ocr.showResults(source: source, more: operation == .more)
            case .open:
                guard let job else { throw CoreOCRSessionError.invalidInput }
                guard job.library == ocr.library else { throw CoreOCRSessionError.invalidInput }
                guard !ocr.isBusy else { throw CoreOCRSessionError.busy }
                workspace.dismissPreview()
                let generation = workspace.previewIntentID
                try ocr.open(job, command: command)
                let readOperation = ocr.readOperationID
                if let work = ocr.work {
                    Task { [weak workspace] in
                        await work.value
                        guard let workspace else { return }
                        workspace.revealOCRRead(job: job, previewIntent: generation, operation: readOperation)
                    }
                }
            case .resume:
                guard let job else { throw CoreOCRSessionError.invalidInput }; try ocr.resume(job, command: command)
            case .cancel: return .init(success: ocr.cancel(), messageKey: ocr.messageKey)
            case .revise:
                guard let job else { throw CoreOCRSessionError.invalidInput }
                try ocr.saveCorrection(job: job, ordinal: ordinal, text: input.text, command: command)
            case .discard:
                guard let job else { throw CoreOCRSessionError.invalidInput }; try ocr.discard(job: job, ordinal: ordinal)
                return .init(success: true, messageKey: ocr.messageKey)
            case .resolve, .retry:
                guard let job else { throw CoreOCRSessionError.invalidInput }
                try ocr.recover(job, retry: operation == .retry, command: command)
            case .copy:
                guard let job else { throw CoreOCRSessionError.invalidInput }
                do { try ocr.copy(job: job, ordinal: ordinal) }
                catch { return .init(success: false, messageKey: "ocr.copy.failed") }
                return .init(success: true, messageKey: "ocr.copied")
            case .page:
                guard let job else { throw CoreOCRSessionError.invalidInput }
                try ocr.selectPage(job: job, ordinal: ordinal)
                return .init(success: true, messageKey: ocr.messageKey)
            }
            return .init(success: false, messageKey: ocr.messageKey)
        } catch CoreOCRSessionError.pending { return .init(success: false, messageKey: "ocr.uncertain") }
        catch CoreOCRSessionError.busy { return .init(success: false, messageKey: "ocr.running") }
        catch CoreOCRSessionError.dirtyDraft { return .init(success: false, messageKey: "core.tasks.unsaved") }
        catch { return .init(success: false, messageKey: "ocr.failed") }
    }

    static func configuration(languages: [String] = ["zh-Hans", "en-US"]) throws -> OCRConfiguration {
        try .init(engineIdentifier: "com.apple.Vision.VNRecognizeTextRequest", engineRevision: 3, languages: languages,
            raster: .init(maximumDimension: 12000, pdfDPI: 300, maximumPixelCount: 24_000_000))
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, let ocr = workspace.ocr, !ocr.isRetired,
              workspace.registry.action(for: id) === self, step.registration == registration else { throw CoreOCRSessionError.invalidInput }
        var input = CoreOCRActionInput(), fields: [String: String] = [:]
        for (key, values) in step.parameters {
            if key == "source" {
                for value in values {
                    guard case .target(let word) = value, let object = try workspace.resourceTarget(word),
                          let resource = try workspace.resources?.readTarget(.reference(object)) else { throw CoreOCRSessionError.invalidInput }
                    input.sources.append(resource.content.reference)
                }
            } else {
                guard values.count == 1 else { throw CoreOCRSessionError.invalidInput }
                switch values[0] {
                case .text(let text): fields[key] = text
                case .unsignedInteger(let value): fields[key] = String(value)
                default: throw CoreOCRSessionError.invalidInput
                }
            }
        }
        if let version = fields["version"] {
            guard input.sources.count == 1, let id = UUID(uuidString: version) else { throw CoreOCRSessionError.invalidInput }
            input.sources[0] = .init(object: input.sources[0].object, contentRevision: .init(rawValue: id))
        }
        if let job = fields["job"], job != "@current" {
            guard let id = UUID(uuidString: job) else { throw CoreOCRSessionError.invalidInput }
            input.job = .init(library: ocr.library, invocation: .init(rawValue: id))
        }
        if let page = fields["page"] {
            guard let value = Int(page), value > 0 else { throw CoreOCRSessionError.invalidInput }; input.ordinal = value - 1
        }
        if let pages = fields["pages"], pages != "all" { input.pages = .explicit(try Self.pages(pages)) }
        input.text = fields["text"]
        if let languages = fields["languages"] { input.configuration = try Self.configuration(languages: languages.split(separator: ",").map(String.init)) }
        let command = ocr.commandBuffer.capture(source), result = invoke(input, command: command)
        if result.success { ocr.commandBuffer.acknowledge(command) }
        return result
    }
    private static func pages(_ text: String) throws -> [Int] {
        var result: [Int] = []
        for part in text.split(separator: ",", omittingEmptySubsequences: false) {
            let pair = part.split(separator: "-", omittingEmptySubsequences: false)
            guard let first = pair.first.flatMap({ Int($0) }), first > 0 else { throw CoreOCRSessionError.invalidInput }
            if pair.count == 1 { result.append(first) }
            else {
                guard pair.count == 2, let last = Int(pair[1]), last >= first, last - first < 1000 else { throw CoreOCRSessionError.invalidInput }
                result += Array(first...last)
            }
            guard result.count <= 1000 else { throw CoreOCRSessionError.invalidInput }
        }
        guard !result.isEmpty, Set(result).count == result.count else { throw CoreOCRSessionError.invalidInput }; return result
    }
    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreOCRSessionError.invalidInput }
        let bound = try CommandBinder.bind(syntax, registrations: CoreOCROperation.allCases.map(\.registration))
        guard bound.steps.count == 1, let step = bound.steps.first, step.registration.contract.id == operation.rawValue else {
            throw CoreOCRSessionError.invalidInput
        }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension StandardActionCatalog {
    static func coreOCRActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CoreOCROperation.allCases.filter { $0 != .copy || workspace.ocr?.canCopy == true }
            .map { CoreOCRAction($0, workspace: workspace) }
    }
}
