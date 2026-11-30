import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreCollectionOperation: String, CaseIterable {
    case create, open, rename, add, remove, move, delete, restore, save, discard, list, more, resolve, retry
    case openMember = "open-member", inspectRecycled = "inspect-recycled"
    case createSmart = "create-smart", editQuery = "edit-query", refreshQuery = "refresh-query"
    case moreResults = "more-results", openResult = "open-result", backToQuery = "back-to-query"
    var id: String { "collection." + rawValue }
    var requiresSmart: Bool { [.createSmart, .editQuery, .refreshQuery, .moreResults, .openResult, .backToQuery].contains(self) }
    var chinese: String {
        switch self {
        case .create: "创建"
        case .open: "打开"
        case .rename: "改名"
        case .add: "加入"
        case .remove: "移除"
        case .move: "移动"
        case .delete: "回收"
        case .restore: "恢复"
        case .inspectRecycled: "检查回收集合"
        case .save: "保存标题"
        case .discard: "放弃草稿"
        case .list: "列表"
        case .more: "更多"
        case .resolve: "核对"
        case .retry: "重试"
        case .openMember: "打开成员"
        case .createSmart: "创建智能"
        case .editQuery: "修改查询"
        case .refreshQuery: "刷新查询"
        case .moreResults: "更多结果"
        case .openResult: "打开结果"
        case .backToQuery: "返回智能集合"
        }
    }
    var registration: CommandRegistration {
        var parameters: [CommandParameter] = []
        if [.open, .rename, .add, .remove, .move, .delete, .restore, .openMember, .inspectRecycled, .editQuery, .openResult].contains(self) {
            parameters.append(.init(key: "target", type: .target, required: true, positional: true))
        }
        if self == .create || self == .rename || self == .createSmart { parameters.append(.init(key: "title", type: .text, required: true)) }
        if self == .createSmart || self == .editQuery {
            parameters += [.init(key: "text", type: .text), .init(key: "types", type: .text), .init(key: "tags", type: .text)]
        }
        if self == .add {
            parameters += [.init(key: "kind", type: .choice(["task", "record", "resource", "bookmark"]), required: true),
                .init(key: "member", type: .target, required: true), .init(key: "version", type: .text)]
        }
        if [.remove, .move, .openMember].contains(self) { parameters.append(.init(key: "member", type: .text, required: true)) }
        if self == .move { parameters.append(.init(key: "position", type: .text, required: true)) }
        if self == .save || self == .discard { parameters.append(.init(key: "target", type: .target)) }
        if self == .refreshQuery { parameters.append(.init(key: "target", type: .target, positional: true)) }
        if self == .list { parameters.append(.init(key: "scope", type: .choice(["active", "recycled"]))) }
        if self == .restore || self == .inspectRecycled { parameters.append(.init(key: "revision", type: .text)) }
        if self == .resolve || self == .retry {
            parameters += [.init(key: "request", type: .text, required: true), .init(key: "invocation", type: .text, required: true)]
        }
        return .init(contract: .init(id: id, version: 1), syntax: .init(paths: [["collection", rawValue], ["集合", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}
struct CoreCollectionActionInput {
    var keepsPage = false
    var beforeLifecycleAction: (() throws -> Void)?
    var target: CollectionTargetLookup?
    var title: String?
    var creator = false
    var memberTarget: CollectionMemberTarget?
    var member: RelationID?
    var position: Int?
    var request: CommitRequestRef?
    var mode: CoreCollectionListMode?
    var expectedRevision: ObjectRevision?
    var query: ContentSearchQuery?
    var searchSource: CoreSearchSource?
    var searchResult: ObjectRef?
    var searchLocation: ContentSearchLocation?
    var returnTicket: UUID?
}
@MainActor final class CoreCollectionAction: BaseAction, CoreCommandAction {
    let operation: CoreCollectionOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }
    init(_ operation: CoreCollectionOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: .init(operation.id), titleKey: "collections.action." + operation.rawValue,
            englishTitle: operation.rawValue, chineseTitle: operation.chinese,
            commandNames: operation.registration.syntax.paths.map { $0.joined(separator: " ") }, category: .collection, recordsUndo: false)
    }
    func invoke(_ input: CoreCollectionActionInput = .init(), command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let collections = workspace.collections, workspace.registry.action(for: id) === self else {
            return .init(success: false, messageKey: "collections.failed")
        }
        do {
            switch operation {
            case .list, .more: try collections.reload(more: operation == .more, mode: input.mode, command: command)
            case .create, .createSmart:
                guard let title = input.title, operation == .create || input.query != nil else { throw CoreCollectionFailure.invalidInput }
                try collections.create(title, query: operation == .createSmart ? input.query : nil, fromCreator: input.creator, command: command)
            case .editQuery:
                guard let query = input.query else { throw CoreCollectionFailure.invalidInput }
                try collections.mutate(try target(input), query: query, command: command)
            case .open, .refreshQuery:
                let lookup = operation == .open ? try target(input) : input.target
                try workspace.openCollectionTarget(lookup, source: input.searchSource, command: command,
                    refresh: operation == .refreshQuery, keepsPage: input.keepsPage)
                return .init(success: false, messageKey: collections.messageKey)
            case .moreResults, .openResult:
                return try workspace.performSmartResult(operation, input: input, command: command)
            case .backToQuery:
                try workspace.returnToSmartCollection(input.returnTicket, command: command)
                return .init(success: false, messageKey: collections.messageKey)
            case .rename:
                guard let title = input.title else { throw CoreCollectionFailure.invalidInput }
                try collections.mutate(try target(input), title: title, command: command)
            case .add:
                guard let member = input.memberTarget else { throw CoreCollectionFailure.invalidInput }
                try collections.mutate(try target(input), members: { old in
                    old.members.contains(where: { $0.target == member }) ? old.members : old.members + [.init(id: .fresh(), target: member)]
                }, command: command)
            case .remove:
                guard let id = input.member else { throw CoreCollectionFailure.invalidInput }
                try collections.mutate(try target(input), members: { old in
                    guard old.members.contains(where: { $0.id == id }) else { throw CoreCollectionFailure.invalidInput }
                    return old.members.filter { $0.id != id }
                }, command: command)
            case .move:
                guard let id = input.member, let position = input.position else { throw CoreCollectionFailure.invalidInput }
                try collections.mutate(try target(input), members: { old in
                    guard position >= 1, position <= old.members.count,
                          let index = old.members.firstIndex(where: { $0.id == id }) else {
                        throw CoreCollectionFailure.invalidInput
                    }
                    var result = old.members; let member = result.remove(at: index); result.insert(member, at: position - 1); return result
                }, command: command)
            case .delete: try collections.delete(try target(input), command: command)
            case .restore:
                try collections.restore(try target(input), revision: input.expectedRevision, command: command, beforeCommit: input.beforeLifecycleAction)
            case .inspectRecycled:
                try collections.inspectRecycled(try target(input), expected: input.expectedRevision) {
                    try input.beforeLifecycleAction?()
                }
                if !input.keepsPage { workspace.dismissPreview(); workspace.navigation.selectedTab = .collections }
                collections.inspectionTab = workspace.navigation.tabGeneration
                if let command { workspace.tasks.commandBuffer.acknowledge(command) }
                return .init(success: true, messageKey: "core.trash.inspected")
            case .save:
                guard let object = try draftTarget(input.target, collections: collections), let draft = collections.drafts[object] else {
                    throw CoreCollectionFailure.invalidInput
                }
                try collections.save(draft, command: command)
            case .discard:
                try collections.discard(try draftTarget(input.target, collections: collections), command: command)
                workspace.dismissPreview(); workspace.navigation.selectedTab = .collections
                return .init(success: true, messageKey: collections.messageKey)
            case .resolve, .retry:
                guard let ref = input.request else { throw CoreCollectionFailure.invalidInput }
                try collections.recover(ref, retry: operation == .retry, command: command)
            case .openMember:
                guard let member = input.member else { throw CoreCollectionFailure.invalidInput }
                try collections.openMember(try target(input), member: member, command: command) { target, submission in
                    try workspace.openCollectionMember(target, command: submission)
                }
                return .init(success: false, messageKey: collections.messageKey)
            }
            if !input.keepsPage { workspace.dismissPreview(); workspace.navigation.selectedTab = .collections }
            return .init(success: false, messageKey: collections.messageKey)
        } catch CoreCollectionFailure.busy { return .init(success: false, messageKey: "collections.processing") }
        catch CoreCollectionFailure.dirtyDraft { return .init(success: false, messageKey: "collections.dirty") }
        catch { return .init(success: false, messageKey: "collections.failed") }
    }
    private func target(_ input: CoreCollectionActionInput) throws -> CollectionTargetLookup {
        guard let target = input.target else { throw CoreCollectionFailure.invalidInput }; return target
    }
    private func draftTarget(_ target: CollectionTargetLookup?, collections: CoreCollectionsSession) throws -> ObjectRef? {
        guard let target else { return collections.editing }
        switch target {
        case .reference(let object): return object == collections.creator.object ? nil : object
        case .name(let title):
            let matches = collections.drafts.values.filter { $0.title.utf8.elementsEqual(title.utf8) || $0.baseline.title.utf8.elementsEqual(title.utf8) }
            guard matches.count == 1 else { throw CoreCollectionFailure.invalidInput }; return matches[0].baseline.reference.object
        }
    }
    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, let collections = workspace.collections else { throw CoreCollectionFailure.invalidInput }
        let buffer = workspace.tasks.commandBuffer, submitted = buffer.capture(source)
        guard buffer.matches(submitted) else { throw CoreCollectionFailure.invalidInput }
        var fields: [String: String] = [:], targets: [String: CommandWord] = [:]
        for (key, values) in step.parameters {
            guard values.count == 1 else { throw CoreCollectionFailure.invalidInput }
            switch values[0] {
            case .text(let text), .choice(let text): fields[key] = text
            case .target(let word): targets[key] = word
            default: throw CoreCollectionFailure.invalidInput
            }
        }
        var input = CoreCollectionActionInput(title: fields["title"])
        if operation == .list { input.mode = fields["scope"].flatMap(CoreCollectionListMode.init(rawValue:)) ?? .active }
        if let raw = fields["revision"] {
            guard let revision = UUID(uuidString: raw) else { throw CoreCollectionFailure.invalidInput }
            input.expectedRevision = .init(rawValue: revision)
        }
        if operation == .openResult, let word = targets["target"] {
            let shown = try workspace.currentSmartSearch()
            guard let snapshot = shown.session.snapshot else { throw ContentSearchError.staleHit }
            input.searchResult = try CoreSearchCommandInput.target(word, workspace: workspace, snapshot: snapshot)
            input.searchSource = shown.session.source
        } else if let word = targets["target"] { input.target = try Self.lookup(word, collections: collections) }
        if operation == .createSmart || operation == .editQuery {
            do {
                input.query = try CoreSearchCommandInput.criteria(text: fields["text"] ?? "", types: fields["types"], tags: fields["tags"],
                    workspace: workspace, defaultTypes: CollectionSnapshot.smartTypes)
            } catch LibraryTagError.unavailable { return .init(success: false, messageKey: "content.search.unavailableTag") }
        }
        if operation == .add {
            guard let kind = fields["kind"], let word = targets["member"] else { throw CoreCollectionFailure.invalidInput }
            input.memberTarget = try workspace.collectionMember(kind: kind, word: word, version: fields["version"])
        } else if let raw = fields["member"] {
            guard let id = UUID(uuidString: raw) else { throw CoreCollectionFailure.invalidInput }; input.member = .init(rawValue: id)
        }
        if let raw = fields["position"] { guard let value = Int(raw) else { throw CoreCollectionFailure.invalidInput }; input.position = value }
        if let raw = fields["request"], let invocation = fields["invocation"] {
            guard let id = UUID(uuidString: raw), let invocation = UUID(uuidString: invocation) else { throw CoreCollectionFailure.invalidInput }
            input.request = .init(library: workspace.library, invocation: .init(rawValue: invocation), request: .init(rawValue: id))
        }
        guard buffer.matches(submitted) else { throw CoreCollectionFailure.invalidInput }
        return invoke(input, command: submitted)
    }
    static func lookup(_ word: CommandWord, collections: CoreCollectionsSession) throws -> CollectionTargetLookup {
        switch try CommandTargetResolver.classify(word, in: .init(library: collections.library)) {
        case .lookup(.definition(let object)): return .reference(object)
        case .lookup(.name(let name)): return .name(name)
        case .current:
            guard let editing = collections.editing else { throw CoreCollectionFailure.invalidInput }; return .reference(editing)
        default: throw CoreCollectionFailure.invalidInput
        }
    }
    override func perform(arguments: ParsedActionArguments, context: ActionContext) throws -> ActionExecutionOutput {
        guard case .command(let syntax) = try CommandParser.parse(arguments.rawInput) else { throw CoreCollectionFailure.invalidInput }
        let bound = try CommandBinder.bind(syntax, registrations: [registration])
        guard bound.steps.count == 1, let step = bound.steps.first else { throw CoreCollectionFailure.invalidInput }
        let result = try performCommand(step, source: arguments.rawInput)
        guard result.success else { throw ActionExecutionError.executionFailed(result.messageKey) }
        return .init(message: L10n.string(String.LocalizationValue(result.messageKey), locale: .current))
    }
}
extension StandardActionCatalog {
    static func coreCollectionActions(workspace: CoreWorkspaceSession) -> [BaseAction] {
        CoreCollectionOperation.allCases.filter { !$0.requiresSmart || workspace.collections?.supportsSmartCollections == true }
            .map { CoreCollectionAction($0, workspace: workspace) }
    }
}
extension CoreWorkspaceSession {
    func installCollections(_ collections: CoreCollectionsSession) {
        self.collections = collections; registry.register(StandardActionCatalog.coreCollectionActions(workspace: self))
        collections.onFeedback = { [weak tasks] in tasks?.reportFeedback($0) }
        if let parents = collections.parents {
            registry.register(StandardActionCatalog.coreCollectionParentActions(workspace: self))
            parents.onFeedback = { [weak tasks] in tasks?.reportFeedback($0) }
        }
        collections.onDisplaySnapshot = { [weak self] in self?.refreshCollectionTitles($0) }
        collections.onSmartSelection = { [weak self, weak collections] value in
            if let collections { self?.presentSmartCollection(value, in: collections) }
        }
        collections.onSmartMountChanged = { [weak self, weak collections] in
            if let collections { self?.installSmartCollectionObservers(collections) }
        }
        installSmartCollectionObservers(collections)
    }
    func refreshCollectionTitles(_ snapshot: CollectionSnapshot) {
        for object in Set(snapshot.members.map(\.target.object)) { _ = referenceDisplayTitle(object, refresh: true) }
    }
    @discardableResult func invokeCollection(_ operation: CoreCollectionOperation, input: CoreCollectionActionInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.id)) as? CoreCollectionAction else { return false }
        let result = action.invoke(input); tasks.reportFeedback(result.messageKey); return result.success
    }
    func openCollectionMember(_ target: CollectionMemberTarget, command: CoreCommandSubmission? = nil) throws -> Bool {
        switch target {
        case .task(let object):
            let value = try tasks.readTarget(.definition(object))
            guard tasks.invoke(.open, input: .init(snapshot: value)) else { throw CoreCollectionFailure.invalidInput }
        case .record(let object):
            guard invokeRecord(.open, input: .init(target: object)) else { throw CoreCollectionFailure.invalidInput }
        case .bookmark(let object):
            guard open(.current(object), position: .object, command: command) else { throw CoreCollectionFailure.invalidInput }
        case .resource(let ref):
            guard resources != nil else { throw CoreCollectionFailure.invalidInput }
            startResourcePreview(ref, command: command); return false
        }
        return true
    }
    func collectionMember(kind: String, word: CommandWord, version: String?) throws -> CollectionMemberTarget {
        let classified = try CommandTargetResolver.classify(word, in: .init(library: library))
        guard case .lookup(let lookup) = classified else { throw CoreCollectionFailure.invalidInput }
        return try collectionMember(kind: kind, lookup: lookup, version: version)
    }
    func collectionMember(kind: String, name: String, version: String?) throws -> CollectionMemberTarget {
        try collectionMember(kind: kind, lookup: .name(name), version: version)
    }
    private func collectionMember(kind: String, lookup: TaskTargetLookup, version: String?) throws -> CollectionMemberTarget {
        if kind == "task", version == nil { return try .task(tasks.readTarget(lookup).definition.reference.object) }
        switch lookup {
        case .definition(let object):
            if kind == "record", version == nil { return try .record(records.readTarget(.reference(object)).metadata.reference.object) }
            if kind == "resource" { return try resourceMember(.reference(object), version: version) }
            if kind == "bookmark", version == nil { return try .bookmark(currentBookmark(object).reference.object) }
        case .name(let name):
            if kind == "record", version == nil { return try .record(records.readTarget(.name(name)).metadata.reference.object) }
            if kind == "resource" { return try resourceMember(.name(name), version: version) }
            if kind == "bookmark", version == nil, let bookmarks { return try .bookmark(bookmarks.activeTarget(.name(name)).reference.object) }
        case .occurrence: break
        }
        throw CoreCollectionFailure.invalidInput
    }
    private func resourceMember(_ lookup: ResourceTargetLookup, version: String?) throws -> CollectionMemberTarget {
        guard let resources else { throw CoreCollectionFailure.invalidInput }
        let object = try resources.readTarget(lookup).metadata.reference.object
        if let version {
            guard let id = UUID(uuidString: version) else { throw CoreCollectionFailure.invalidInput }
            return .resource(.fixed(.init(object: object, contentRevision: .init(rawValue: id))))
        }
        return .resource(.current(object))
    }
}
