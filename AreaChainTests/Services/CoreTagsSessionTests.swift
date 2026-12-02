import ApplicationCore
import CoreContracts
import Domain
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTagsSessionTests {
    @Test func directTagCommandsAndOrdinarySearchOpenTheSameDirectory() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedTask("Synthetic item", body: "Literal #no-create")
        let tags = try #require(f.workspace.tags)
        #expect(!f.command("/tag assign Missing --kind task --target \"Synthetic item\""))
        let missing = try tags.port.readTag(.name("Missing"))
        #expect(missing == nil)
        try #require(f.command("/tag create \"#Zebra Label\""))
        let created = try tags.port.readTag(.name("#zebra label"))
        let original = try #require(created)
        try #require(f.command("/tag assign \"#zebra label\" --kind task --target \"Synthetic item\""))
        try #require(f.command("/tag find \"#zebra label\""))
        #expect(f.workspace.navigation.selectedTab == .tags && tags.shownMembers.count == 1)
        #expect(tags.shownMembers.first?.object == item.definition.reference)
        try #require(f.command("/tag list --kind task --target \"Synthetic item\""))
        #expect(tags.memberResult?.object == item.definition.reference.object)
        #expect(tags.attached[.task]?.tags == [original])
        f.task.session.commandDraft = "Zebra Label"
        try await f.settle()
        #expect(f.search.items.map(\.kind) == [.tag])
        let object = original.reference.object
        let source = "/search open id:\(object.library.rawValue.uuidString)/\(object.object.rawValue.uuidString) --title"
        try #require(f.command(source))
        await f.search.pendingOperation?.value
        for _ in 0..<80 where f.task.session.commandDraft == source { await Task.yield() }
        #expect(f.workspace.navigation.selectedTab == .tags && tags.current == original && !f.workspace.hasPreview)
        #expect(f.task.session.commandDraft == "Zebra Label" && f.search.query?.text == "Zebra Label")
        #expect(tags.shownMembers.count == 1)
        try #require(f.command("/content close"))
        #expect(f.search.isPresented && f.search.items.map(\.kind) == [.tag] && f.task.session.commandDraft == "Zebra Label")
        let saved = try f.task.store.readTask(item.occurrence.reference)
        #expect(saved == item)
    }

    @Test func tagNavigationReturnsToTheOriginalQueryAndRejectsAChangedEdge() throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedTask("Synthetic original")
        _ = try f.seedTask("Other page")
        f.workspace.installTags(CoreTagTestPort(store: f.task.store, losesReply: false, memberPageSize: 1))
        let tags = try #require(f.workspace.tags)
        try #require(f.command("/tag create Direct"))
        try #require(f.command("/tag assign Direct --kind task --target \"Synthetic original\""))
        try #require(f.command("/tag assign Direct --kind task --target \"Other page\""))
        try #require(f.command("/tag find Direct"))
        try #require(f.command("/tag find Direct --more"))
        let archivedRow = try #require(tags.shownMembers.first { $0.object == item.definition.reference })
        let original = try #require(tags.current)
        let member = TagMemberRef(object: item.definition.reference.object, kind: .task)
        let originalInput = CoreTagInput(tag: original, member: member, observedEdge: archivedRow.relationship,
            mount: tags.portGeneration, display: tags.displayGeneration, memberRevision: archivedRow.object,
            tabGeneration: f.workspace.navigation.tabGeneration)
        f.workspace.navigation.selectedTab = .diary
        f.workspace.navigation.selectedTab = .tags
        #expect(!f.workspace.invokeTag(.openMember, input: originalInput))
        try #require(f.command("/tag open-member Direct --kind task --target \"Synthetic original\""))
        #expect(f.workspace.navigation.selectedTab == .allItems && f.task.session.editing == item.occurrence.reference)
        try #require(f.command("/tag back"))
        #expect(f.workspace.navigation.selectedTab == .tags && tags.current == original && tags.shownMembers.count == 2)
        #expect(!f.workspace.invokeTag(.openMember, input: originalInput))
        let freshInput = CoreTagInput(tag: original, member: member, observedEdge: archivedRow.relationship,
            mount: tags.portGeneration, display: tags.displayGeneration, memberRevision: archivedRow.object,
            tabGeneration: f.workspace.navigation.tabGeneration)
        let before = archivedRow.relationship
        let removal = TagMembership(tag: before.tag, member: before.member, id: before.id, revision: .fresh(), isLinked: false)
        _ = try f.task.store.commitTag(.init(reference: f.task.request(),
            mutation: .membership(.init(tag: original.reference, expectedRevision: before.revision, proposed: removal))))
        #expect(!f.workspace.invokeTag(.openMember, input: freshInput))
        #expect(f.workspace.navigation.selectedTab == .tags)
    }

    @Test func recycledNameConflictKeepsOriginalRelationAndRequiresExplicitRename() throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let actual = try f.seedTask("Literal task")
        let tags = try #require(f.workspace.tags)
        try #require(f.command("/tag create Work"))
        let lookup = try tags.port.readTag(.name("Work"))
        let original = try #require(lookup)
        try #require(f.command("/tag assign Work --kind task --target \"Literal task\""))
        let member = TagMemberRef(object: actual.definition.reference.object, kind: .task)
        let edge = try tags.port.readTagMembership(original.reference.object, member: member)
        try #require(f.command("/tag recycle Work"))
        try #require(f.command("/tag create ＷＯＲＫ"))
        let collision = "/tag restore work"
        #expect(!f.command(collision))
        #expect(f.task.session.commandDraft == collision && f.workspace.messageKey == "core.tags.restoreConflict")
        let page = try tags.port.tags(on: member, limit: 10, after: nil)
        #expect(page.items.isEmpty)
        try #require(f.command("/tag rename work --recycled --name \"Old work\""))
        try #require(f.command("/tag restore \"Old work\""))
        let restored = try tags.port.readTagMembership(original.reference.object, member: member)
        #expect(restored == edge)
        try #require(f.command("/tag unassign \"Old work\" --kind task --target \"Literal task\""))
        let inactive = try tags.port.readTagMembership(original.reference.object, member: member)
        #expect(inactive?.id == edge?.id && inactive?.isLinked == false)
    }

    @Test func draftsAndLostReplyPreventClosingOrReconnectUntilTheOriginalResultIsChecked() throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedTask("Synthetic detail")
        let adapter = CoreTagTestPort(store: f.task.store)
        f.workspace.installTags(adapter)
        let tags = try #require(f.workspace.tags)
        let member = TagMemberRef(object: item.definition.reference.object, kind: .task)
        let temporary = ObjectRef(library: f.task.library, object: .fresh())
        let edits: [((String) -> Void, () -> Void)] = [
            ({ tags.createName = $0 }, { tags.createName = "" }),
            ({ tags.renameNames[temporary] = $0 }, { tags.renameNames.removeValue(forKey: temporary) }),
            ({ tags.memberNames[member] = $0 }, { tags.memberNames.removeValue(forKey: member) })
        ]
        for (type, discard) in edits {
            type("Synthetic draft")
            #expect(!f.workspace.checkCanClose() && f.workspace.hasWindowCloseProtection(excluding: nil))
            discard()
            #expect(f.workspace.checkCanClose() && !f.workspace.hasWindowCloseProtection(excluding: nil))
        }
        var reconnects = 0
        f.task.session.installReconnect { reconnects += 1; return f.task.store }
        #expect(!f.command("/tag create \"Saved once\""))
        let pending = try #require(tags.pending?.request.reference)
        let stored = try f.task.store.readTag(.name("Saved once"))
        #expect(stored != nil)
        f.task.session.commandDraft = ""
        #expect(!f.workspace.checkCanClose() && f.workspace.hasWindowCloseProtection(excluding: nil))
        #expect(!f.command("/task reconnect") && reconnects == 0)
        #expect(f.workspace.invokeTag(.resolve, input: .init(reference: pending, mount: tags.portGeneration)))
        #expect(tags.pending == nil && f.task.session.commandDraft == "/task reconnect")
        try #require(f.command("/tag list"))
        #expect(f.workspace.checkCanClose() && !f.workspace.hasWindowCloseProtection(excluding: nil))
        #expect(f.command("/task reconnect") && reconnects == 1)
        let history = try f.task.store.readBusinessHistory()
        #expect(history.events.filter { $0.kind == .tag }.count == 1)
    }
}

struct CoreTagTestPort: TagPersistencePort {
    let store: TemporaryTaskStore
    var losesReply = true
    var memberPageSize: Int?
    var afterTagRead: (@Sendable (TagLookup, LibraryTag?) throws -> LibraryTag?)?
    func readTag(_ target: TagLookup) throws -> LibraryTag? {
        let tag = try store.readTag(target)
        if let afterTagRead { return try afterTagRead(target, tag) }
        return tag
    }
    func listTags(recycled: Bool, limit: Int, after: TagCursor?) throws -> TagPage {
        try store.listTags(recycled: recycled, limit: limit, after: after)
    }
    func tags(on member: TagMemberRef, limit: Int, after: TagCursor?) throws -> TagPage { try store.tags(on: member, limit: limit, after: after) }
    func tagMembers(_ tag: ObjectRef, limit: Int, after: TagCursor?) throws -> TagMemberPage {
        try store.tagMembers(tag, limit: min(memberPageSize ?? limit, limit), after: after)
    }
    func readTagTaskDefinition(name: String) throws -> ObjectRef? { try store.readTagTaskDefinition(name: name) }
    func readTagMembership(_ tag: ObjectRef, member: TagMemberRef) throws -> TagMembership? {
        try store.readTagMembership(tag, member: member)
    }
    func readTaggedMember(_ tag: ObjectRevisionRef, member: TagMemberRef) throws -> TagMember? {
        try store.readTaggedMember(tag, member: member)
    }
    func commitTag(_ request: LocalTagRequest) throws -> CommitOutcome<TagStoredValue> {
        let actual = try store.commitTag(request)
        if losesReply, case .committed = actual { return .indeterminate(request.reference) }
        return actual
    }
    func resolveTag(_ reference: CommitRequestRef) throws -> CommitOutcome<TagStoredValue>? { try store.resolveTag(reference) }
}
