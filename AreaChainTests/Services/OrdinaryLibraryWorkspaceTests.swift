import ApplicationCore
import CoreContracts
import Domain
import Foundation
@testable import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct OrdinaryLibraryWorkspaceTests {
    @Test func commandsOpenTheRealLibraryAndPreserveTheSameObjectsAfterRecreatingTheHost() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture()
        let host = fixture.makeSession()
        let storeName = "Durable library"
        let missing = "/library open"
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(missing, in: host))
        await host.work?.value
        #expect(host.workspace == nil && host.messageKey == "library.missing" && host.commandBuffer.text == missing)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.libraryRoot.path).isEmpty)
        let closedAction = try #require(host.registry.action(for: "library.create") as? OrdinaryLibraryAction)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/资料库 创建", in: host))
        await host.work?.value
        let workspace = try #require(host.workspace)
        let closeAction = try #require(host.registry.action(for: "library.close") as? OrdinaryLibraryAction)
        #expect(host.commandBuffer.text.isEmpty)
        #expect(!closedAction.invoke().success)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/task create --title \"\(storeName) task\"", in: host))
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/record create \"Stored body\" --title \"\(storeName) record\"", in: host))
        let task = try #require(workspace.tasks.items.first)
        let record = try #require(workspace.records.items.first)
        let source = try fixture.resourceFile()
        let command = "/resource import --source \"\(source.path)\" --name \"\(storeName) file\""
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(command, in: host))
        let pending = try #require(workspace.resourceWork)
        let close = "/library close"
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(close, in: host))
        #expect(host.workspace === workspace && host.commandBuffer.text == close && host.messageKey == "resources.processing")
        await pending.value
        let resource = try #require(workspace.resources?.items.first)
        let ids = [task.definition.reference.object, record.metadata.reference.object, resource.metadata.reference.object]
        #expect(ids.allSatisfy { $0.library == workspace.library })

        workspace.tasks.createTitle = "Uncommitted title"
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(close, in: host))
        #expect(host.workspace === workspace && host.commandBuffer.text == close && host.messageKey == "core.tasks.unsaved")
        workspace.tasks.createTitle = ""
        let stale = host.commandBuffer.capture(close)
        host.commandBuffer.text = "/task create --title \"Later input\""
        #expect(!closeAction.invoke(command: stale).success)
        #expect(!closeAction.invoke(command: host.commandBuffer.capture(host.commandBuffer.text)).success)
        #expect(host.commandBuffer.text.contains("Later input") && host.workspace === workspace)
        #expect(OrdinaryLibraryWorkspaceFixture.submit(close, in: host))
        #expect(host.workspace == nil && host.commandBuffer.text.isEmpty && host.messageKey == "library.closed")

        let fresh = fixture.makeSession()
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library open", in: fresh))
        await fresh.work?.value
        let reopened = try #require(fresh.workspace)
        #expect(reopened !== workspace && reopened.library == workspace.library)
        #expect(reopened.tasks.items == [task] && reopened.records.items == [record])
        #expect(reopened.resources?.items == [resource])
        let reader = try #require(reopened.resources)
        let saved = try await reader.openContent(.fixed(resource.content.reference))
        #expect(saved.bytes == fixture.resourceBytes)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/search query \"\(storeName)\"", in: fresh))
        let search = try #require(reopened.search)
        await search.pendingOperation?.value
        #expect(Set(search.items.map(\.object.object)) == Set(ids))
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/资料库 关闭", in: fresh))
        #expect(fresh.workspace == nil && fresh.commandBuffer.text.isEmpty)
    }

    @Test func missingSourceHasNoImportActionAndAnAmbiguousSlotCannotActivate() async throws {
        let f = try OrdinaryLibraryWorkspaceFixture()
        let host = f.makeSession(withSource: false)
        let oldClosedAction = try #require(host.registry.action(for: "library.open") as? OrdinaryLibraryAction)
        let initialBuffer = host.commandBuffer
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: host))
        host.commandBuffer.text = "Retain input typed while opening"
        await host.work?.value
        let original = try #require(host.workspace)
        #expect(host.commandBuffer !== initialBuffer && host.commandBuffer.text == "Retain input typed while opening")
        let retired = try #require(host.registry.action(for: "library.close") as? OrdinaryLibraryAction)
        #expect(original.resources != nil)
        for action in ["resource.import", "resource.source", "resource.draft-new"] {
            #expect(host.registry.action(for: .init(action)) == nil)
        }
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host))
        #expect(!oldClosedAction.invoke().success && host.work == nil)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library open", in: host))
        await host.work?.value
        #expect(host.workspace?.library == original.library)
        #expect(!retired.invoke().success && host.workspace != nil)
        host.commandBuffer.text = "/search clear"
        original.tasks.commandBuffer.text = "/search clear"
        _ = original.submit("/search clear")
        #expect(host.commandBuffer.text == "/search clear")
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: host))
        try OrdinaryLocalLibrary.synthetic(root: f.libraryRoot, library: .fresh()).create()
        let command = "/library open"
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(command, in: host))
        await host.work?.value
        #expect(host.workspace == nil && host.messageKey == "library.ambiguous")
        #expect(host.commandBuffer.text == command)
    }

    @Test func failedCloseKeepsTheCurrentQueryPreviewAndRealLibraryLease() async throws {
        let f = try OrdinaryLibraryWorkspaceFixture()
        var rejectClose = true
        let host = OrdinaryLibraryWorkspaceSession(slot: f.slot, closeStore: { store in
            if rejectClose { throw TaskPersistenceError.busy }
            try store.close()
        })
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: host))
        await host.work?.value
        let workspace = try #require(host.workspace)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/task create --title \"Preview content\" --body \"Original body\"", in: host))
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/search query \"Preview content\"", in: host))
        let search = try #require(workspace.search)
        await search.pendingOperation?.value
        let result = try #require(search.items.first)
        #expect(workspace.invokeSearch(.open, input: .init(object: result.object.object, source: search.source)))
        await search.pendingOperation?.value
        let preview = try #require(workspace.preview)
        workspace.restoreSearchInput("Preview content")
        let query = search.query, items = search.items, tab = workspace.navigation.selectedTab
        let input = host.commandBuffer.text
        let close = try #require(host.registry.action(for: "library.close") as? OrdinaryLibraryAction)
        #expect(!close.invoke().success && host.messageKey == "library.closeFailed")
        #expect(host.workspace === workspace && workspace.preview === preview && workspace.navigation.selectedTab == tab)
        #expect(host.commandBuffer.text == input && search.query == query && search.items == items)
        #expect(throws: OrdinaryLocalLibraryError.busy) {
            try f.slot.openExisting()
        }
        rejectClose = false
        #expect(close.invoke().success && host.workspace == nil)
    }

    @Test func validStoreWithIncompleteTaskAggregateNeverMountsAWorkspaceAndReleasesTheLease() async throws {
        let f = try OrdinaryLibraryWorkspaceFixture()
        let original = try f.slot.createAndOpen()
        let object = ObjectRef(library: original.library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "Only metadata", kind: .oneTime)
        let occurrence = try TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh())
        try original.store.createTask(definition, occurrence: occurrence)
        try original.store.close()
        let host = f.makeSession(), command = "/library open"
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(command, in: host))
        await host.work?.value
        #expect(host.workspace == nil && host.commandBuffer.text == command && host.messageKey == "library.failed")
        let reopened = try f.slot.openExisting()
        defer { try? reopened.store.close() }
        #expect(reopened.library == original.library)
        #expect(try reopened.store.readDefinition(object) == definition)
        #expect(try reopened.store.readOccurrence(occurrence.reference) == occurrence)
    }
}

@MainActor final class OrdinaryLibraryWorkspaceFixture {
    private let root: URL
    let libraryRoot: URL
    private let sources: URL
    let slot: OrdinaryLocalLibrary.Slot
    let resourceBytes = Data("Ordinary library managed resource".utf8)

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AreaChain-OrdinaryWorkspace-" + UUID().uuidString)
        libraryRoot = root.appendingPathComponent("Libraries", isDirectory: true)
        sources = root.appendingPathComponent("Sources", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: false)
        slot = try OrdinaryLocalLibrary.synthetic(root: libraryRoot, library: .fresh()).singleSlot
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func makeSession(withSource: Bool = true) -> OrdinaryLibraryWorkspaceSession {
        .init(slot: slot, resourceSourceReader: withSource ? .init(root: sources) : nil)
    }

    func resourceFile() throws -> URL {
        let file = sources.appendingPathComponent("Synthetic.txt")
        try resourceBytes.write(to: file, options: .withoutOverwriting)
        return file
    }

    static func submit(_ command: String, in session: OrdinaryLibraryWorkspaceSession) -> Bool {
        session.commandBuffer.text = command
        return session.submit()
    }
}
