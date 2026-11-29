import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreBookmarkArchiveOperation: String, CaseIterable {
    case fetch
    case list = "snapshot-list"
    case more = "snapshot-more"
    case open = "snapshot-open"
    case close = "snapshot-close"
    case resolve = "snapshot-resolve"
    case retry = "snapshot-retry"
    case stop = "snapshot-stop"

    var id: String { "bookmark." + rawValue }
    var titleKey: String { "bookmarks.offline.action." + rawValue }
    var chinese: String {
        switch self {
        case .fetch: "保存离线内容"
        case .list: "离线版本"
        case .more: "更多离线版本"
        case .open: "打开离线版本"
        case .close: "关闭离线阅读"
        case .resolve: "核对离线保存"
        case .retry: "重试离线保存"
        case .stop: "停止抓取"
        }
    }

    var registration: CommandRegistration {
        var parameters: [CommandParameter] = []
        if self == .resolve || self == .retry || self == .stop {
            parameters = [.init(key: "request", type: .text, required: self != .resolve),
                .init(key: "invocation", type: .text, required: self != .resolve)]
            if self == .resolve { parameters += [.init(key: "target", type: .target), .init(key: "version", type: .text)] }
        } else if self != .close {
            parameters.append(.init(key: "target", type: .target, required: true, positional: true))
        }
        if self == .open { parameters += [.init(key: "version", type: .text), .init(key: "block", type: .text)] }
        return .init(contract: .init(id: id, version: 1), syntax: .init(paths: [["bookmark", rawValue], ["收藏", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}

struct CoreBookmarkArchiveActionInput {
    var word: CommandWord?
    var bookmark: BookmarkSnapshot?
    var revision: ContentRevision?
    var position: BodyLocation.Position = .object
    var request: CommitRequestRef?
    var readerID: UUID?
}

@MainActor final class CoreBookmarkArchiveAction: BaseAction, CoreCommandAction {
    let operation: CoreBookmarkArchiveOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreBookmarkArchiveOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation
        self.workspace = workspace
        super.init(id: .init(operation.id), titleKey: operation.titleKey, englishTitle: operation.rawValue, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .collection, recordsUndo: false)
    }

    func invoke(_ input: CoreBookmarkArchiveActionInput, command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, workspace.registry.action(for: id) === self,
              let bookmarks = workspace.bookmarks, let archive = bookmarks.archive, !archive.isRetired else {
            return .init(success: false, messageKey: "bookmarks.offline.unavailable")
        }
        do {
            try bookmarks.requireCurrent(command)
            if operation == .stop {
                guard let ref = input.request else { throw BookmarkOfflineError.invalidRequest }
                try archive.stop(ref, command: command)
                if let command { workspace.tasks.commandBuffer.acknowledge(command) }
                return .init(success: true, messageKey: archive.messageKey)
            }
            if operation == .resolve || operation == .retry {
                let origin = try recoveryReference(input, bookmarks: bookmarks, archive: archive)
                try archive.recover(origin.request, retry: operation == .retry, version: origin.version, command: command)
                return .init(success: false, messageKey: archive.messageKey)
            }
            if operation == .close {
                guard input.readerID.map(archive.acceptsReader) ?? true else { throw BookmarkOfflineError.invalidRequest }
                archive.closeReader()
            } else {
                let source = try self.source(input, bookmarks: bookmarks)
                try bookmarks.requireCurrent(command)
                if try run(source, input: input, bookmarks: bookmarks, archive: archive, command: command) {
                    workspace.revealBookmarks()
                    return .init(success: false, messageKey: archive.messageKey)
                }
            }
            workspace.revealBookmarks()
            if let command { workspace.tasks.commandBuffer.acknowledge(command) }
            return .init(success: true, messageKey: "bookmarks.offline.ready")
        } catch {
            return .init(success: false, messageKey: error is CoreBookmarkFailure ? "bookmarks.unsaved" : "bookmarks.offline.unavailable")
        }
    }

    private func recoveryReference(_ input: CoreBookmarkArchiveActionInput, bookmarks: CoreBookmarkSession,
                                   archive: CoreBookmarkArchiveSession) throws -> (request: CommitRequestRef, version: ContentVersionRef?) {
        if let request = input.request {
            guard request.library == bookmarks.library, input.word == nil, input.bookmark == nil, input.revision == nil else {
                throw BookmarkOfflineError.invalidRequest
            }
            return (request, nil)
        }
        guard operation == .resolve else { throw BookmarkOfflineError.invalidRequest }
        let bookmark = try source(input, bookmarks: bookmarks)
        let object = bookmark.reference.object
        let version: ContentVersionRef
        if let revision = input.revision { version = .init(object: object, contentRevision: revision) }
        else { version = try archive.newest(object) }
        return try (archive.originalRequest(version), version)
    }

    private func source(_ input: CoreBookmarkArchiveActionInput, bookmarks: CoreBookmarkSession) throws -> BookmarkSnapshot {
        if let seen = input.bookmark {
            let current = try bookmarks.current(seen.reference.object)
            guard current == seen, !current.isRecycled else { throw BookmarkOfflineError.staleBookmark }
            return current
        }
        guard let word = input.word else { throw BookmarkOfflineError.invalidRequest }
        return try bookmarks.readTarget(word)
    }

    private func run(_ source: BookmarkSnapshot, input: CoreBookmarkArchiveActionInput, bookmarks: CoreBookmarkSession,
                     archive: CoreBookmarkArchiveSession, command: CoreCommandSubmission?) throws -> Bool {
        let object = source.reference.object
        switch operation {
        case .fetch:
            try bookmarks.requireSavedArchiveSource(object)
            try archive.list(object)
            try archive.fetch(source, command: command)
            return true
        case .open:
            try bookmarks.open(source, command: command)
            try archive.open(object, revision: input.revision, position: input.position)
        case .list, .more:
            try archive.list(object, more: operation == .more)
        default: throw BookmarkOfflineError.invalidRequest
        }
        return false
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, workspace.bookmarks?.archive?.isRetired == false, workspace.registry.action(for: id) === self,
              step.registration == registration else { throw BookmarkOfflineError.invalidRequest }
        let command = workspace.tasks.commandBuffer.capture(source)
        var input = CoreBookmarkArchiveActionInput(), request: UUID?, invocation: UUID?
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw BookmarkOfflineError.invalidRequest }
            switch (key, values[0]) {
            case ("target", .target(let word)): input.word = word
            case (_, .text(let text)):
                guard let id = UUID(uuidString: text) else { throw BookmarkOfflineError.invalidRequest }
                switch key {
                case "version": input.revision = .init(rawValue: id)
                case "block": input.position = .block(.init(rawValue: id))
                case "request": request = id
                case "invocation": invocation = id
                default: throw BookmarkOfflineError.invalidRequest
                }
            default: throw BookmarkOfflineError.invalidRequest
            }
        }
        if request != nil || invocation != nil {
            guard let request, let invocation else { throw BookmarkOfflineError.invalidRequest }
            input.request = .init(library: workspace.library, invocation: .init(rawValue: invocation), request: .init(rawValue: request))
        }
        return invoke(input, command: command)
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw BookmarkOfflineError.invalidRequest }
        let bound = try CommandBinder.bind(syntax, registrations: [registration])
        guard bound.steps.count == 1, let step = bound.steps.first else { throw BookmarkOfflineError.invalidRequest }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension CoreWorkspaceSession {
    func installBookmarkArchive(port: any BookmarkOfflinePersistencePort, resources: any ResourcePersistencePort,
                                client: CoreBookmarkHTTP?, observeWrite: CoreBookmarkArchiveWriteObservation? = nil) {
        let session = CoreBookmarkArchiveSession(port: port, resources: resources, client: client, buffer: tasks.commandBuffer,
            observeWrite: observeWrite)
        bookmarks?.archive = session
        registry.register(CoreBookmarkArchiveOperation.allCases.filter { $0 != .fetch || session.canFetch }
            .map { CoreBookmarkArchiveAction($0, workspace: self) })
        session.onFeedback = { [weak tasks] in tasks?.reportFeedback($0) }
    }

    @discardableResult
    func openBookmarkReaderContent(
        _ target: ContentReference, position: BodyLocation.Position, archive: CoreBookmarkArchiveSession, readerID: UUID
    ) -> Bool {
        guard bookmarks?.archive === archive, archive.acceptsReader(readerID) else { return false }
        return open(target, position: position)
    }

    func bookmarkReference(_ object: ObjectRef, fixed: Bool) throws -> ContentReference {
        guard fixed else { return .current(object) }
        guard let archive = bookmarks?.archive else { throw DocumentObjectReadError.versionUnavailable }
        return try .fixed(archive.newest(object))
    }

    func invokeBookmarkArchive(_ operation: CoreBookmarkArchiveOperation, input: CoreBookmarkArchiveActionInput = .init()) {
        guard let action = registry.action(for: .init(operation.id)) as? CoreBookmarkArchiveAction else { return }
        let result = action.invoke(input)
        tasks.reportFeedback(result.messageKey)
    }
}
