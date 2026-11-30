import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreBookmarkOperation: String, CaseIterable {
    case create, edit, open, save, discard, recycle, restore, list, refresh, more, resolve, retry
    case inspectRecycled = "inspect-recycled"

    var id: String { "bookmark." + rawValue }
    var titleKey: String { "bookmarks.action." + rawValue }
    var chinese: String {
        switch self {
        case .create: "创建"
        case .edit: "修改"
        case .open: "打开"
        case .save: "保存草稿"
        case .discard: "放弃草稿"
        case .recycle: "回收"
        case .restore: "恢复"
        case .inspectRecycled: "检查回收收藏"
        case .list: "列表"
        case .refresh: "刷新"
        case .more: "更多"
        case .resolve: "核对"
        case .retry: "重试"
        }
    }

    var registration: CommandRegistration {
        var parameters: [CommandParameter] = []
        if [.edit, .open, .recycle, .restore, .inspectRecycled].contains(self) {
            parameters.append(.init(key: "target", type: .target, required: true, positional: true))
        }
        if self == .create || self == .edit {
            parameters += [.init(key: "url", type: .text, required: self == .create),
                .init(key: "title", type: .text), .init(key: "notes", type: .text)]
        }
        if self == .list { parameters.append(.init(key: "scope", type: .choice(["active", "recycled"]))) }
        if self == .refresh || self == .more { parameters.append(.init(key: "scope", type: .choice(["bookmarks", "references"]))) }
        if self == .save || self == .discard { parameters.append(.init(key: "draft", type: .choice(["new", "current"]))) }
        if self == .resolve || self == .retry {
            parameters += [.init(key: "request", type: .text, required: true), .init(key: "invocation", type: .text, required: true)]
        }
        return .init(contract: .init(id: id, version: 1), syntax: .init(paths: [["bookmark", rawValue], ["收藏", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}

struct CoreBookmarkActionInput {
    var target: CommandWord?
    var snapshot: BookmarkSnapshot?
    var expectedTombstone: ObjectRevisionRef?
    var keepsPage = false
    var beforeInspection: (() throws -> Void)?
    var url: String?
    var title: String?
    var notes: String?
    var recycled: Bool?
    var references = false
    var newDraft = false
    var draftID: UUID?
    var request: CommitRequestRef?

    func text(basedOn original: CoreBookmarkText = .init()) -> CoreBookmarkText {
        var value = original
        if let url { value.url = url }
        if let title { value.title = title }
        if let notes { value.notes = notes }
        return value
    }
}

@MainActor final class CoreBookmarkAction: BaseAction, CoreCommandAction {
    let operation: CoreBookmarkOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreBookmarkOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.id), titleKey: operation.titleKey, englishTitle: operation.rawValue, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .collection, recordsUndo: false)
    }

    func invoke(_ input: CoreBookmarkActionInput, command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let bookmarks = workspace.bookmarks, workspace.registry.action(for: id) === self else {
            return .init(success: false, messageKey: "bookmarks.unavailable")
        }
        let success = bookmarks.run {
            try bookmarks.requireCurrent(command)
            switch operation {
            case .create: try bookmarks.create(input.text(), command: command)
            case .edit:
                guard input.url != nil || input.title != nil || input.notes != nil else { throw CoreBookmarkFailure.invalid }
                let target = try self.target(input, in: bookmarks)
                try bookmarks.edit(target, text: input.text(basedOn: .init(target)), command: command)
            case .open:
                let value = try target(input, in: bookmarks)
                try bookmarks.open(value, command: command)
            case .inspectRecycled:
                let expected: ObjectRevisionRef
                if let value = input.expectedTombstone { expected = value }
                else { expected = try target(input, in: bookmarks).reference }
                try bookmarks.inspectRecycled(expected) { try input.beforeInspection?() }
            case .recycle, .restore:
                let value = try target(input, in: bookmarks)
                try bookmarks.setRecycled(value, to: operation == .recycle, command: command)
            case .save, .discard: try draftAction(input, in: bookmarks, command: command)
            case .list: try bookmarks.refresh(recycled: input.recycled ?? false)
            case .refresh, .more:
                if input.references { try bookmarks.refreshReferences(more: operation == .more) }
                else { try bookmarks.refresh(more: operation == .more) }
            case .resolve, .retry:
                guard let request = input.request else { throw CoreBookmarkFailure.invalid }
                try bookmarks.recover(request, retry: operation == .retry, command: command)
            }
        }
        if success {
            if !input.references, !input.keepsPage { workspace.revealBookmarks() }
            if operation == .inspectRecycled { bookmarks.inspectionTab = workspace.navigation.tabGeneration }
            if let command { workspace.tasks.commandBuffer.acknowledge(command) }
        }
        return .init(success: success, messageKey: bookmarks.messageKey)
    }

    private func target(_ input: CoreBookmarkActionInput, in session: CoreBookmarkSession) throws -> BookmarkSnapshot {
        if let value = input.snapshot {
            if operation == .open { return try session.current(value.reference.object) }
            return value
        }
        guard let word = input.target else { throw CoreBookmarkFailure.invalid }
        return try session.readTarget(word, recycled: operation == .restore || operation == .inspectRecycled || (operation == .open && session.recycled),
            allowOtherStateForID: operation != .edit)
    }

    private func draftAction(_ input: CoreBookmarkActionInput, in session: CoreBookmarkSession, command: CoreCommandSubmission?) throws {
        guard let draft = input.newDraft ? session.creator : session.activeDraft, input.draftID == nil || input.draftID == draft.id else {
            throw CoreBookmarkFailure.invalid
        }
        if operation == .discard {
            try session.discard(draft.baseline?.reference.object)
        } else if let old = draft.baseline {
            try session.edit(old, text: draft.text, origin: draft.id, command: command)
        } else {
            try session.create(draft.text, origin: draft.id, command: command)
        }
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace else { throw CoreBookmarkFailure.invalid }
        let command = workspace.tasks.commandBuffer.capture(source)
        var text: [String: String] = [:], target: CommandWord?
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreBookmarkFailure.invalid }
            switch values[0] {
            case .text(let value), .choice(let value): text[key] = value
            case .target(let value): target = value
            default: throw CoreBookmarkFailure.invalid
            }
        }
        var input = CoreBookmarkActionInput(target: target, url: text["url"], title: text["title"], notes: text["notes"],
            recycled: text["scope"].map { $0 == "recycled" }, references: text["scope"] == "references", newDraft: text["draft"] == "new")
        if operation == .resolve || operation == .retry {
            guard let request = text["request"].flatMap(UUID.init(uuidString:)),
                  let invocation = text["invocation"].flatMap(UUID.init(uuidString:)) else { throw CoreBookmarkFailure.invalid }
            input.request = .init(library: workspace.library, invocation: .init(rawValue: invocation), request: .init(rawValue: request))
        }
        return invoke(input, command: command)
    }

    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreBookmarkFailure.invalid }
        let bound = try CommandBinder.bind(syntax, registrations: [registration])
        guard bound.steps.count == 1, let step = bound.steps.first else { throw CoreBookmarkFailure.invalid }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}

extension CoreWorkspaceSession {
    func invokeBookmark(_ operation: CoreBookmarkOperation, input: CoreBookmarkActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.id)) as? CoreBookmarkAction else { return false }
        let outcome = action.invoke(input)
        tasks.reportFeedback(outcome.messageKey)
        return outcome.success
    }

    func revealBookmarks() {
        search?.dismissResultsForNavigation()
        dismissPreview()
        if navigation.selectedTab != .bookmarks { navigation.selectedTab = .bookmarks }
    }

    func currentBookmark(_ object: ObjectRef) throws -> BookmarkSnapshot {
        guard let bookmarks else { throw CoreContentFailure.invalidTarget }
        return try bookmarks.activeTarget(.object(object))
    }

    func presentBookmark(_ value: BookmarkSnapshot, for target: ContentReference, position: BodyLocation.Position,
                         command: CoreCommandSubmission? = nil) throws {
        guard target.object == value.reference.object, !value.isRecycled, let bookmarks else { throw CoreContentFailure.invalidTarget }
        switch target {
        case .current:
            guard position == .object else { throw DocumentObjectReadError.missingLocation }
            try bookmarks.open(value, command: command)
        case .fixed(let version):
            guard let archive = bookmarks.archive else { throw DocumentObjectReadError.versionUnavailable }
            try bookmarks.open(value, command: command)
            try archive.open(value.reference.object, revision: version.contentRevision, position: position)
        }
        revealBookmarks()
        tasks.reportFeedback("bookmarks.ready")
    }

    func presentBookmarkSearch(_ opened: ContentSearchOpened) throws -> Bool {
        guard opened.hit.kind == .bookmark else {
            if opened.bookmark != nil || opened.bookmarkOffline != nil { throw CoreContentFailure.invalidTarget }
            return false
        }
        guard let value = opened.bookmark, value.reference == opened.hit.object, !value.isRecycled,
              opened.resource == nil, opened.hit.resourceVersion == nil,
              let bookmarks else { throw CoreContentFailure.invalidTarget }
        guard try bookmarks.current(value.reference.object) == value else { throw ContentSearchError.staleHit }
        if let snapshot = opened.bookmarkOffline {
            guard snapshot.version == opened.hit.documentVersion, snapshot.version.object == value.reference.object,
                  let located = opened.location, located.object.document == snapshot.document,
                  let archive = bookmarks.archive else { throw CoreContentFailure.invalidTarget }
            try bookmarks.open(value)
            try archive.show(snapshot, position: located.location.position)
            revealBookmarks()
        } else {
            guard opened.location == nil else { throw CoreContentFailure.invalidTarget }
            try presentBookmark(value, for: .current(value.reference.object), position: .object)
        }
        return true
    }
}
