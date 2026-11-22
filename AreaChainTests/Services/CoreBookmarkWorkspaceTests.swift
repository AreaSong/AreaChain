import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreBookmarkWorkspaceTests {
    private let literal = "https://例子.测试/A%2f?needle=link#保留"

    @Test func ordinaryWorkspaceOpensTheSameBookmarkFromSearchDocumentAndCollectionAfterColdReopen() async throws {
        let disk = try OrdinaryLibraryWorkspaceFixture(), host = disk.makeSession(withSource: false)
        let submit = OrdinaryLibraryWorkspaceFixture.submit
        #expect(!submit("/library create", host))
        await host.work?.value
        let workspace = try #require(host.workspace), bookmarks = try #require(workspace.bookmarks)
        try #require(submit("/bookmark create --url \(literal) --title Saved --notes NoteNeedle", host))
        let first = try #require(bookmarks.items.first)
        #expect(first.url.utf8.elementsEqual(literal.utf8))
        try #require(submit("/收藏 创建 --url \(literal) --title Duplicate", host))
        #expect(bookmarks.items.count == 2 && Set(bookmarks.items.map(\.reference.object)).count == 2)
        #expect(!submit("/bookmark open \(literal)", host) && bookmarks.messageKey == "bookmarks.ambiguous")
        #expect(!submit("/bookmark edit Saved --url \"\"", host) && bookmarks.messageKey == "bookmarks.invalidURL")
        try #require(submit("/bookmark edit Saved --notes \"\"", host))
        let cleared = try #require(bookmarks.items.first { $0.reference.object == first.reference.object })
        #expect(cleared.url.utf8.elementsEqual(literal.utf8) && cleared.title == "Saved" && cleared.notes.isEmpty)
        try #require(submit("/bookmark edit Saved --notes NoteNeedle", host))
        try await assertSearchAndRelations(host, workspace: workspace, reference: first.reference.object)
        try #require(submit("/bookmark recycle Saved", host))
        #expect(!workspace.open(.current(first.reference.object), position: .object))
        try #require(submit("/bookmark list --scope recycled", host))
        let tombstone = try #require(bookmarks.items.first)
        try #require(submit("/bookmark restore Saved", host))
        #expect(bookmarks.items.isEmpty)
        let target = word(first.reference.object)
        #expect(!submit("/content open \(target) --owner bookmark --version \(UUID())", host))
        try #require(submit("/content open \(target) --owner bookmark", host))
        let current = try #require(bookmarks.activeDraft?.baseline)
        #expect(current.reference.object == first.reference.object && current.reference != tombstone.reference && !current.isRecycled)
        try #require(submit("/library close", host))
        let fresh = disk.makeSession(withSource: false)
        #expect(!submit("/library open", fresh))
        await fresh.work?.value
        try #require(submit("/bookmark open Saved", fresh))
        #expect(fresh.workspace?.bookmarks?.activeDraft?.baseline == current)
        try #require(submit("/library close", fresh))
    }

    private func assertSearchAndRelations(_ host: OrdinaryLibraryWorkspaceSession, workspace: CoreWorkspaceSession,
                                          reference: ObjectRef) async throws {
        let submit = OrdinaryLibraryWorkspaceFixture.submit
        let cases: [(String, ContentSearchLocation)] = [("Saved", .title), ("needle=link", .url), ("NoteNeedle", .notes)]
        for (query, field) in cases {
            try #require(submit("/search query \(query)", host))
            await workspace.search?.pendingOperation?.value
            let hit = try #require(workspace.search?.items.first { $0.object.object == reference })
            #expect(hit.kind == .bookmark && hit.locations == [field] && hit.documentVersion == nil)
        }
        try #require(submit("/search open Saved --notes", host))
        await workspace.search?.pendingOperation?.value
        #expect(workspace.navigation.selectedTab == .bookmarks && workspace.bookmarks?.activeDraft?.baseline?.reference.object == reference)
        try #require(submit("/task create --title Task", host))
        try #require(submit("/record create Body --title Record", host))
        for (owner, title) in [("task", "Task"), ("record", "Record")] {
            try #require(submit("/content reference-add \(title) --owner \(owner) --to Saved --to-owner bookmark", host))
        }
        let links = try workspace.objects.readBacklinks(to: reference)
        #expect(links.count == 2 && links.allSatisfy { $0.target == .current(reference) })
        for relation in links { try #require(workspace.open(relation.target, position: .object)) }
        #expect(workspace.bookmarks?.activeDraft?.baseline?.reference.object == reference)
        #expect(!submit("/collection create --title Mixed", host))
        await workspace.collections?.work?.value
        try #require(workspace.collections?.items.count == 1)
        for (kind, title) in [("task", "Task"), ("record", "Record"), ("bookmark", "Saved")] {
            #expect(!submit("/collection add Mixed --kind \(kind) --member \(title)", host))
            await workspace.collections?.work?.value
            #expect(host.commandBuffer.text.isEmpty)
        }
        let mixed = try #require(workspace.collections?.items.first)
        let member = try #require(mixed.members.last)
        #expect(member.target == .bookmark(reference) && mixed.members.count == 3)
        #expect(!submit("/collection open-member Mixed --member \(member.id.rawValue)", host))
        await workspace.collections?.work?.value
        #expect(workspace.navigation.selectedTab == .bookmarks && workspace.bookmarks?.activeDraft?.baseline?.reference.object == reference)
    }

    @Test func originalRequestRecoveryPreservesLaterSameTextAndNeverResubmitsComposer() throws {
        let f = try BookmarkFixture(); defer { try? f.store.close() }
        let session = try #require(f.workspace.bookmarks)
        session.creator.text.url = literal
        session.creator.text.title = "Saved"
        f.port.loseNextReply = true
        #expect(!f.command("/bookmark save --draft new"))
        let original = try #require(session.pendingRequests.first)
        #expect(session.closeIssue == "bookmarks.uncertain")
        #expect(!f.command("/bookmark save --draft new"))
        #expect(!f.command("/bookmark discard --draft new") && f.port.writes.count == 1)
        try #require(f.recover(original))
        #expect(session.creator.text.url.isEmpty && f.port.writes.count == 1)
        try #require(f.command("/bookmark open Saved"))
        let draft = try #require(session.activeDraft), object = try #require(draft.baseline?.reference.object)
        draft.text.notes = "Newest local text"
        f.port.loseNextReply = true
        #expect(!f.command("/bookmark save"))
        let edit = try #require(session.pendingRequests.first)
        let editText = draft.text
        draft.text.notes = "Other"; draft.text = editText
        let external = f.store
        let changed = try f.changeNotesDirectly(object, to: "New authority")
        try #require(f.recover(edit))
        #expect(session.activeDraft === draft && draft.text == editText && draft.isDirty && f.port.writes.count == 2)
        let stored = try external.readBookmark(object)
        #expect(stored == changed)
        try #require(f.command("/bookmark discard"))
        try #require(f.command("/bookmark open Saved"))
        #expect(session.activeDraft?.baseline == changed)
        try #require(f.recover(original))
        #expect(session.activeDraft?.baseline == changed && f.port.writes.count == 2)
    }

    @Test func changingTheInputDuringAuthoritativeLookupPreventsWrite() throws {
        let f = try BookmarkFixture(); defer { try? f.store.close() }
        try #require(f.command("/bookmark create --url \(literal) --title Saved"))
        let source = "/bookmark edit Saved --title NeverSaved"
        f.port.onLookup = { f.workspace.tasks.commandDraft = source }
        #expect(!f.command(source) && f.workspace.tasks.commandDraft == source && f.port.writes.count == 1)
        f.port.onLookup = nil
        try #require(f.command("/bookmark open Saved"))
        #expect(f.workspace.bookmarks?.activeDraft?.baseline?.title == "Saved")
    }

    @Test func historyReadPreservesCleanEqualInputAndRetryRechecksTheCommandBeforeWriting() throws {
        let f = try BookmarkFixture(); defer { try? f.store.close() }
        try #require(f.command("/bookmark create --url \(literal) --title Saved"))
        let original = try #require(f.port.writes.first?.reference)
        try #require(f.command("/bookmark open Saved"))
        let session = try #require(f.workspace.bookmarks), draft = try #require(session.activeDraft), old = try #require(draft.baseline)
        let updated = try f.changeNotesDirectly(old.reference.object, to: "Updated outside the editor")
        let sameText = draft.text
        f.port.onReadResult = { draft.text = sameText }
        try #require(f.recover(original))
        #expect(session.activeDraft === draft && draft.baseline == old && draft.text == sameText && !draft.isDirty)
        #expect(session.items == [updated] && f.port.writes.count == 1)

        f.port.onReadResult = nil
        f.port.skipNextCommit = true
        #expect(!f.command("/bookmark create --url https://example.test --title Pending"))
        let pending = try #require(session.pendingRequests.first)
        let retry = f.recoveryCommand(pending)
        f.port.onReadResult = { f.workspace.tasks.commandDraft = retry }
        #expect(!f.command(retry) && f.port.writes.count == 2 && f.workspace.tasks.commandDraft == retry)
        f.port.onReadResult = nil
        try #require(f.recover(pending))
        #expect(f.port.writes.count == 3 && f.port.writes[1] == f.port.writes[2] && session.pendingRequests.isEmpty)
    }

    @Test func referenceAndMembershipActionsRejectReenteredCommandsBeforeStagingOrWriting() async throws {
        let f = try BookmarkFixture(); defer { try? f.store.close() }
        try #require(f.command("/bookmark create --url \(literal) --title Saved"))
        try #require(f.command("/task create --title Task"))
        try #require(f.command("/record create Body --title Record"))
        try #require(f.command("/record open Record"))
        let editor = try #require(f.workspace.records.activeDraft?.document)
        let savedTask = try f.workspace.tasks.readTarget(.name("Task")), before = editor.document
        let reference = "--to Saved --to-owner bookmark"
        for source in ["/content reference-add Task --owner task \(reference)", "/content reference-add @current --owner record --draft \(reference)"] {
            f.port.onLookup = { f.workspace.tasks.commandDraft = source }
            #expect(!f.command(source) && f.workspace.tasks.commandDraft == source)
        }
        let stored = try f.store.readObjectDocument(savedTask.definition.reference.object)
        #expect(stored?.document == savedTask.document && editor.document == before)
        f.port.onLookup = nil
        try #require(f.command("/content reference-add @current --owner record --draft \(reference)"))
        #expect(editor.document.relations.count == 1)

        let collections = CoreCollectionsSession(port: f.store, library: f.workspace.library, commandBuffer: f.workspace.tasks.commandBuffer)
        f.workspace.installCollections(collections)
        #expect(!f.command("/collection create --title Mixed"))
        await collections.work?.value
        let source = "/collection add Mixed --kind bookmark --member Saved"
        f.port.onLookup = { f.workspace.tasks.commandDraft = source }
        #expect(!f.command(source) && collections.work == nil && f.workspace.tasks.commandDraft == source)
        f.port.onLookup = nil
        #expect(!f.command(source))
        f.workspace.tasks.commandDraft = source
        await collections.work?.value
        #expect(collections.items.first?.members.isEmpty == true && f.workspace.tasks.commandDraft == source)
        #expect(!f.command(source))
        await collections.work?.value
        #expect(collections.items.first?.members.count == 1 && f.workspace.tasks.commandDraft.isEmpty)
    }

    private func word(_ object: ObjectRef) -> String { "id:\(object.library.rawValue)/\(object.object.rawValue)" }
}

@MainActor private final class BookmarkFixture {
    let disk: OrdinaryLibraryWorkspaceFixture
    let store: TemporaryTaskStore
    let workspace: CoreWorkspaceSession
    let port: BookmarkFaultPort

    init() throws {
        disk = try OrdinaryLibraryWorkspaceFixture()
        let opened = try disk.slot.createAndOpen()
        store = opened.store; port = BookmarkFaultPort(store)
        workspace = try CoreWorkspaceAssembly(port: store, library: opened.library,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection())).makeWorkspace()
        workspace.bookmarks?.replacePort(port)
    }

    func command(_ text: String) -> Bool {
        workspace.tasks.commandDraft = text
        return workspace.tasks.submitCommand()
    }

    func recover(_ ref: CommitRequestRef) -> Bool {
        command(recoveryCommand(ref))
    }

    func recoveryCommand(_ ref: CommitRequestRef) -> String {
        "/bookmark retry --request \(ref.request.rawValue) --invocation \(ref.invocation.rawValue)"
    }

    func changeNotesDirectly(_ object: ObjectRef, to notes: String) throws -> BookmarkSnapshot {
        let saved = try store.readBookmark(object)
        let baseline = try #require(saved)
        let changed = try BookmarkSnapshot(reference: .init(object: object, revision: .fresh()), url: baseline.url, title: baseline.title,
            notes: notes, createdAt: baseline.createdAt, modifiedAt: baseline.modifiedAt)
        let outcome = try store.commitBookmark(.init(reference: .init(library: workspace.library, invocation: .fresh(), request: .fresh()),
            mutation: .replace(changed, expected: baseline.reference.revision)))
        guard case .committed = outcome else { throw CoreBookmarkFailure.invalid }
        return changed
    }
}

private final class BookmarkFaultPort: BookmarkPersistencePort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    var loseNextReply = false
    var skipNextCommit = false
    var writes: [LocalBookmarkRequest] = []
    var onLookup: (() -> Void)?
    var onReadResult: (() -> Void)?

    init(_ store: TemporaryTaskStore) { self.store = store }
    func readBookmark(_ object: ObjectRef) throws -> BookmarkSnapshot? { try store.readBookmark(object) }
    func readBookmarkTarget(_ target: BookmarkTargetLookup, recycled: Bool) throws -> BookmarkSnapshot {
        let result = try store.readBookmarkTarget(target, recycled: recycled)
        onLookup?()
        return result
    }
    func listBookmarks(recycled: Bool, limit: Int, after: ObjectID?) throws -> BookmarkPage {
        try store.listBookmarks(recycled: recycled, limit: limit, after: after)
    }
    func commitBookmark(_ request: LocalBookmarkRequest) throws -> CommitOutcome<BookmarkSnapshot> {
        writes.append(request)
        if skipNextCommit { skipNextCommit = false; return .indeterminate(request.reference) }
        let result = try store.commitBookmark(request)
        if loseNextReply { loseNextReply = false; return .indeterminate(request.reference) }
        return result
    }
    func readBookmarkResult(_ reference: CommitRequestRef) throws -> BookmarkStoredResult? {
        let result = try store.readBookmarkResult(reference)
        onReadResult?()
        return result
    }
    func verifyBookmarkRestorations(_ checks: [BookmarkRestorationCheck]) throws -> [BookmarkRestorationResult] {
        try store.verifyBookmarkRestorations(checks)
    }
}
