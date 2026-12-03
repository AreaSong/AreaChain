import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreTagOperation: String, CaseIterable {
    case create, rename, list, assign, unassign, find, recycle, restore, resolve, retry
    case openMember = "open-member"
    case back

    var id: ActionID { .init("tag." + rawValue) }

    var chinese: String {
        switch self {
        case .create: "新建"
        case .rename: "改名"
        case .list: "列表"
        case .assign: "添加"
        case .unassign: "移除"
        case .find: "成员"
        case .openMember: "打开成员"
        case .back: "返回"
        case .recycle: "回收"
        case .restore: "恢复"
        case .resolve: "核对"
        case .retry: "重试"
        }
    }

    var registration: CommandRegistration {
        let tag = CommandParameter(key: "tag", type: .target, required: true, positional: true)
        let name = CommandParameter(key: "name", type: .text, required: true, positional: self == .create)
        let more = CommandParameter(key: "more", type: .boolean)
        let recycled = CommandParameter(key: "recycled", type: .boolean)
        let member = CommandParameter(key: "target", type: .target, required: self != .list)
        let kind = CommandParameter(key: "kind", type: .choice(TagMemberKind.allCases.map(\.rawValue)), required: self != .list)
        let parameters: [CommandParameter]
        switch self {
        case .create: parameters = [name]
        case .rename: parameters = [tag, name, recycled]
        case .list: parameters = [more, recycled, kind, member]
        case .find: parameters = [tag, more, recycled]
        case .recycle, .restore: parameters = [tag]
        case .assign, .unassign, .openMember:
            parameters = [tag, kind, member]
        case .back: parameters = []
        case .resolve, .retry: parameters = [.init(key: "invocation", type: .text), .init(key: "request", type: .text)]
        }
        return .init(contract: .init(id: id.rawValue, version: 1), syntax: .init(paths: [["tag", rawValue], ["标签", chinese]],
            parameters: parameters, input: .none, output: .none))
    }
}

struct CoreTagInput {
    var name: String?
    var tag: LibraryTag?
    var member: TagMemberRef?
    var observedEdge: TagMembership?
    var more = false
    var recycled = false
    var cursor: TagCursor?
    var reference: CommitRequestRef?
    var mount: UUID?
    var preserveSearch = false
    var display: UUID?
    var memberRevision: ObjectRevisionRef?
    var returnTicket: UUID?
    var tabGeneration: UUID?
    var beforePresent: (() throws -> Void)?
}

@MainActor final class CoreTagAction: BaseAction, CoreCommandAction {
    let operation: CoreTagOperation
    private weak var workspace: CoreWorkspaceSession?
    var registration: CommandRegistration { operation.registration }

    init(_ operation: CoreTagOperation, workspace: CoreWorkspaceSession) {
        self.operation = operation; self.workspace = workspace
        super.init(id: operation.id, titleKey: "core.tags.action." + operation.rawValue, englishTitle: operation.rawValue,
            chineseTitle: operation.chinese, commandNames: ["tag " + operation.rawValue, "标签 " + operation.chinese],
            category: .tag, recordsUndo: false)
    }

    func invoke(_ input: CoreTagInput, command: CoreCommandSubmission? = nil) -> CoreCommandResult {
        guard let workspace, let tags = workspace.tags, workspace.registry.action(for: id) === self,
              command.map(tags.buffer.matches) ?? true, input.mount.map({ $0 == tags.portGeneration }) ?? true,
              input.tabGeneration.map({ $0 == workspace.navigation.tabGeneration }) ?? true else {
            return .init(success: false, messageKey: "core.tags.unavailable")
        }
        do {
            switch operation {
            case .create:
                guard let name = input.name, input.mount == nil || name.utf8.elementsEqual(tags.createName.utf8) else {
                    throw LibraryTagError.invalidName
                }
                return try tags.create(name, command: command)
            case .rename:
                guard let tag = input.tag, let name = input.name,
                      input.mount == nil || (tags.renameNames[tag.reference.object] ?? tag.name).utf8.elementsEqual(name.utf8) else {
                    throw LibraryTagError.invalidName
                }
                return try tags.rename(tag, name: name, command: command)
            case .recycle, .restore:
                guard let tag = input.tag else { throw LibraryTagError.unavailable }
                return try tags.setRecycled(tag, recycled: operation == .recycle, command: command)
            case .assign, .unassign:
                guard let member = input.member,
                      input.mount == nil || workspace.currentTagMember(member.kind) == member.object else { throw LibraryTagError.unavailable }
                if input.mount != nil, let name = input.name,
                   tags.memberNames[member]?.utf8.elementsEqual(name.utf8) != true { throw LibraryTagError.staleRevision }
                let tag = try input.tag ?? input.name.flatMap { try tags.port.readTag(.name($0)) }
                guard let tag else { throw LibraryTagError.unavailable }
                let prior = if let edge = input.observedEdge { edge } else {
                    try tags.port.readTagMembership(tag.reference.object, member: member)
                }
                return try tags.assign(tag, member: member, prior: prior, linked: operation == .assign, command: command)
            case .openMember: return try workspace.openTaggedMember(input, command: command)
            case .back: return try workspace.returnToTag(input.returnTicket, command: command)
            case .list, .find:
                try reveal(input, workspace: workspace, tags: tags)
                if let command { tags.buffer.acknowledge(command) }
                return .init(success: true, messageKey: "core.tags.ready")
            case .resolve, .retry:
                let result = try tags.recover(input.reference, retry: operation == .retry)
                if result.success, let command { tags.buffer.acknowledge(command) }
                return result
            }
        } catch {
            let key = error as? LibraryTagError == .invalidName ? "core.tags.invalidName" : "core.tags.unavailable"
            return .init(success: false, messageKey: key)
        }
    }

    private func reveal(_ input: CoreTagInput, workspace: CoreWorkspaceSession, tags: CoreTagsSession) throws {
        if operation == .list {
            if let member = input.member {
                guard !input.recycled else { throw LibraryTagError.invalidPage }
                if input.mount != nil, tags.memberResult != member,
                   workspace.currentTagMember(member.kind) != member.object { throw LibraryTagError.unavailable }
                let keepPage = input.mount != nil && tags.memberResult != member
                try tags.listMember(member, more: input.more, observed: input.cursor, reveal: !keepPage)
                if keepPage { return }
            } else {
                guard input.cursor.map({ $0 == tags.nextTag }) ?? true else { throw LibraryTagError.invalidPage }
                try tags.list(more: input.more, recycled: input.recycled)
            }
        } else {
            guard let tag = input.tag, input.cursor.map({ $0 == tags.selection?.next }) ?? true else { throw LibraryTagError.unavailable }
            if let member = input.member, let edge = input.observedEdge {
                let inReverseList = workspace.navigation.selectedTab == .tags && tags.memberResult == member && input.display == tags.displayGeneration
                guard workspace.currentTagMember(member.kind) == member.object || inReverseList,
                      try tags.port.readTaggedMember(tag.reference, member: member)?.relationship == edge else {
                    throw LibraryTagError.staleRevision
                }
            }
            try tags.find(tag.reference.object, more: input.more, expected: tag.reference, beforePresent: input.beforePresent)
        }
        workspace.dismissPreview()
        if input.preserveSearch || (operation == .find && input.more && workspace.canReturnFromTagSearch) {
            tags.searchReturn = workspace.search?.snapshot?.id
            workspace.search?.dismissResultsForNavigation()
        } else {
            tags.searchReturn = nil
            workspace.search?.clear()
        }
        workspace.navigation.selectedTab = .tags
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        guard let workspace, let tags = workspace.tags, step.registration == registration,
              workspace.registry.action(for: id) === self else { throw LibraryTagError.unavailable }
        let command = tags.buffer.capture(source)
        guard tags.buffer.matches(command) else { throw LibraryTagError.unavailable }
        var input = CoreTagInput()
        input.more = step.parameters["more"]?.first == .boolean(true)
        input.recycled = step.parameters["recycled"]?.first == .boolean(true)
        if case .text(let name) = step.parameters["name"]?.first { input.name = name }
        if case .target(let word) = step.parameters["tag"]?.first {
            input.tag = try tag(word, recycled: operation == .restore || input.recycled, in: tags)
        }
        if case .target(let word) = step.parameters["target"]?.first,
           case .choice(let raw) = step.parameters["kind"]?.first, let kind = TagMemberKind(rawValue: raw) {
            input.member = try member(word, kind: kind, workspace: workspace, tags: tags)
        } else if step.parameters["target"] != nil || step.parameters["kind"] != nil {
            throw LibraryTagError.unavailable
        }
        input.reference = try reference(step, library: tags.library)
        return invoke(input, command: command)
    }

    private func tag(_ word: CommandWord, recycled: Bool, in tags: CoreTagsSession) throws -> LibraryTag {
        let lookup: TagLookup
        switch try CommandTargetResolver.classify(word, in: .init(library: tags.library)) {
        case .lookup(.definition(let ref)): lookup = .reference(ref)
        case .lookup(.name(let name)): lookup = recycled ? .recycledName(name) : .name(name)
        case .current:
            guard let current = tags.current?.reference.object else { throw LibraryTagError.unavailable }
            lookup = .reference(current)
        default: throw LibraryTagError.unavailable
        }
        guard let result = try tags.port.readTag(lookup), result.isRecycled == recycled else { throw LibraryTagError.unavailable }
        return result
    }

    private func member(_ word: CommandWord, kind: TagMemberKind, workspace: CoreWorkspaceSession, tags: CoreTagsSession) throws -> TagMemberRef {
        let ref: ObjectRef
        switch try CommandTargetResolver.classify(word, in: .init(library: tags.library)) {
        case .lookup(.definition(let object)): ref = object
        case .current:
            guard let object = workspace.currentTagMember(kind) else { throw LibraryTagError.unavailable }
            ref = object
        case .lookup(.name(let name)):
            if kind == .task {
                guard let object = try tags.port.readTagTaskDefinition(name: name) else { throw LibraryTagError.unavailable }
                ref = object
            } else if kind == .collection, let collections = workspace.collections {
                ref = try collections.tagTarget(.name(name))
            } else { ref = try workspace.objectTarget(word, owner: kind.rawValue) }
        default: throw LibraryTagError.unavailable
        }
        return .init(object: ref, kind: kind)
    }

    private func reference(_ step: BoundCommandStep, library: LibraryID) throws -> CommitRequestRef? {
        let invocation = step.parameters["invocation"]?.first, request = step.parameters["request"]?.first
        if invocation == nil, request == nil { return nil }
        guard case .text(let call) = invocation, case .text(let id) = request else { throw LibraryTagError.unavailable }
        return try .init(library: library, invocation: .init(validating: call), request: .init(validating: id))
    }
}

extension CoreWorkspaceSession {
    var canReturnFromTagSearch: Bool {
        guard navigation.selectedTab == .tags, let source = tags?.searchReturn else { return false }
        return source == search?.snapshot?.id
    }

    func installReconnectGuards() {
        tasks.blocksReconnect = { [weak self] in
            self?.pipeline.requiresSettlement == true || self?.businessHistory?.isBusy == true || self?.tags?.pending != nil
        }
    }

    func cancelSearchBeforeStoreClose() { search?.cancel(); dismissPreview() }
    func finishClosing() { tableImport.cancel(); dashboard.invalidate(); cancelSearchBeforeStoreClose() }

    func presentTagSearch(_ opened: ContentSearchOpened) throws -> Bool {
        guard opened.hit.kind == .tag else { return false }
        guard let tags, opened.location == nil, opened.hit.documentVersion == nil, opened.hit.resourceVersion == nil,
              let current = try tags.port.readTag(.reference(opened.hit.object.object)),
              current.reference == opened.hit.object, !current.isRecycled,
              opened.hit.title?.utf8.elementsEqual(current.name.utf8) == true,
              invokeTag(.find, input: .init(tag: current, mount: tags.portGeneration, preserveSearch: true)) else {
            throw ContentSearchError.staleHit
        }
        return true
    }

    func installTags(_ port: (any TagPersistencePort)?) {
        guard let port else { tags = nil; return }
        if let tags { tags.replacePort(port) }
        else {
            tags = CoreTagsSession(port: port, library: library, buffer: tasks.commandBuffer)
            registry.register(CoreTagOperation.allCases.map { CoreTagAction($0, workspace: self) })
        }
    }

    func currentTagMember(_ kind: TagMemberKind) -> ObjectRef? {
        switch kind {
        case .task: navigation.selectedTab == .allItems ? tasks.activeSharedDraft?.object : nil
        case .record: navigation.selectedTab == .diary ? records.editing : nil
        case .resource: navigation.selectedTab == .attachments ? resources?.editing : nil
        case .bookmark: navigation.selectedTab == .bookmarks ? bookmarks?.editing : nil
        case .collection: navigation.selectedTab == .collections ? collections?.editing : nil
        }
    }

    @discardableResult func invokeTag(_ operation: CoreTagOperation, input: CoreTagInput = .init()) -> Bool {
        guard let action = registry.action(for: operation.id) as? CoreTagAction else { return false }
        let result = action.invoke(input)
        tasks.reportFeedback(result)
        return result.success
    }
}
