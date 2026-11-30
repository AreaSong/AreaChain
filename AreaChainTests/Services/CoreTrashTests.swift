import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTrashTests {
    @Test func sameTombstoneAndSameTabReplacementDoNotInheritOlderReturnTickets() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), host = fixture.makeSession(withSource: false)
        _ = submit("/library create", host)
        await host.work?.value
        let workspace = try #require(host.workspace), trash = try #require(workspace.trash)
        for title in ["First", "Second"] {
            try #require(submit("/bookmark create --url https://example.test/\(title) --title \(title)", host))
            try #require(submit("/bookmark recycle " + title, host))
        }
        try #require(submit("/trash find First --kind bookmark", host))
        await trash.work?.value
        try #require(submit("/trash inspect First --kind bookmark", host))
        let older = try #require(workspace.currentTrashInspection)
        try #require(submit("/trash inspect First --kind bookmark", host))
        let newer = try #require(workspace.currentTrashInspection)
        #expect(older.id != newer.id && older.subject == newer.subject)
        #expect(!workspace.invokeTrash(.back, input: .init(returnSource: older)))
        #expect(workspace.currentTrashInspection?.id == newer.id)
        try #require(submit("/bookmark inspect-recycled Second", host))
        let visible = try #require(workspace.bookmarks?.inspectedTombstone?.reference)
        #expect(visible != newer.subject.tombstone && workspace.currentTrashInspection == nil)
        host.commandBuffer.text = "Later ordinary search"
        #expect(!workspace.invokeTrash(.back, input: .init(returnSource: newer)))
        #expect(host.commandBuffer.text == "Later ordinary search")
        #expect(trash.query?.text.text == "First" && trash.query?.kind == .bookmark)
        try #require(submit("/bookmark create --url https://example.test/live --title Live", host))
        try #require(submit("/trash inspect First --kind bookmark", host))
        let old = try #require(workspace.currentTrashInspection)
        #expect(!submit("/bookmark inspect-recycled Unavailable", host))
        #expect(workspace.currentTrashInspection?.id == old.id)
        try #require(submit("/bookmark open Live", host))
        #expect(workspace.bookmarks?.inspectedTombstone == nil && workspace.currentTrashInspection == nil)
        #expect(!workspace.invokeTrash(.back, input: .init(returnSource: old)))
        host.commandBuffer.text = ""
        try #require(submit("/library close", host))
    }

    @Test func querySuccessAloneCanAcknowledgeAndOldMoreCannotAdvanceTheNewQuery() async throws {
        let fixture = try CoreTaskSessionFixture()
        defer { fixture.close() }
        for title in ["Alpha", "Beta"] {
            let value = try fixture.seed(title)
            let mutation = TaskLifecycleRequest(reference: fixture.request(), expected: value.definition.reference,
                revision: .fresh(), recycled: true, effectiveAt: try .init(Date()))
            guard case .committed = try fixture.store.commitTaskLifecycle(mutation) else { Issue.record("Expected archived fixture"); return }
        }
        let gate = TrashReadReplyGate(), port = TrashQueryFixturePort(store: fixture.store, gate: gate)
        let tasks = CoreTaskSession(port: fixture.store, library: fixture.library)
        let records = try CoreRecordSession(port: fixture.store, library: fixture.library, commandBuffer: tasks.commandBuffer)
        let workspace = CoreWorkspaceSession(tasks: tasks, records: records, objects: port, navigation: .init(boardSelection: .init()))
        let trash = try #require(workspace.trash)
        tasks.commandDraft = "/trash list"
        try #require(workspace.submit(tasks.commandDraft))
        await trash.work?.value
        let oldMore = try #require(CoreTrashMoreTicket(session: trash, workspace: workspace))
        #expect(tasks.commandDraft.isEmpty)

        let oversized = "/trash find " + String(repeating: "x", count: 4_097), before = gate.reads
        tasks.commandDraft = oversized
        #expect(!workspace.submit(oversized))
        #expect(tasks.commandDraft == oversized && gate.reads == before)

        tasks.commandDraft = "/trash find fail"
        try #require(workspace.submit(tasks.commandDraft))
        await trash.work?.value
        #expect(trash.messageKey == "core.trash.failed")
        #expect(tasks.commandDraft == "/trash find fail")

        tasks.commandDraft = "/trash find late"
        try #require(workspace.submit(tasks.commandDraft))
        let first = try #require(trash.work)
        let entered = await Task.detached { gate.entered.wait(timeout: .now() + 5) == .success }.value
        try #require(entered)
        tasks.commandDraft = "/trash list --sort name --kind task"
        try #require(workspace.submit(tasks.commandDraft))
        let laterText = "Later input"
        tasks.commandDraft = laterText
        await trash.work?.value
        gate.release.signal()
        await first.value
        #expect(tasks.commandDraft == laterText)
        #expect(trash.query?.kind == .task && trash.query?.text.text == "" && trash.query?.sort == .name)
        let generation = trash.generation
        #expect(!workspace.invokeTrash(.more, input: .init(moreTicket: oldMore)))
        #expect(trash.generation == generation && trash.items.count == 1)
    }

    @Test func tagNameCollisionAndSupersededRowDoNotRestoreTheWrongTombstone() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), host = fixture.makeSession(withSource: false)
        _ = submit("/library create", host)
        await host.work?.value
        let workspace = try #require(host.workspace), trash = try #require(workspace.trash)
        try #require(submit("/tag create Same", host))
        try #require(submit("/tag recycle Same", host))
        try #require(submit("/trash list --kind tag", host))
        await trash.work?.value
        let item = try #require(trash.items.first)
        let old = CoreTrashRowTicket(item: item, session: trash, workspace: workspace)
        try #require(submit("/tag create Same", host))
        #expect(!submit("/trash restore Same --kind tag", host))
        #expect(host.commandBuffer.text == "/trash restore Same --kind tag")
        let active = try workspace.tags?.port.readTag(.name("Same"))
        let current = try #require(active)
        #expect(current.reference.object != item.tombstone.object)
        #expect(try trash.read(.object(item.tombstone.object, kind: .tag)) == item)
        try #require(submit("/tag recycle Same", host))
        #expect(!submit("/trash restore Same --kind tag", host))
        try #require(submit("/trash list --kind tag", host))
        await trash.work?.value
        #expect(!workspace.invokeTrash(.restore, input: .init(ticket: old)))
        let id = "id:" + item.tombstone.object.library.rawValue.uuidString + "/" + item.tombstone.object.object.rawValue.uuidString
        try #require(submit("/trash restore " + id, host))
        await trash.work?.value
        #expect(trash.items.count == 1 && trash.items.first?.tombstone.object == current.reference.object)
        #expect(try workspace.tags?.port.readTag(.name("Same"))?.reference.object == item.tombstone.object)
        try #require(submit("/library close", host))
    }

    @Test func restoreKeepsUnknownTaskSaveAndRetainedInputInTheOriginalSession() async throws {
        let fixture = try CoreTaskSessionFixture()
        defer { fixture.close() }
        let item = try fixture.seed("Pending task")
        let peer = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: .init(library: fixture.library))
        defer { try? peer.close() }
        let fault = TaskLifecycleReplyPort(fixture.store)
        let tasks = CoreTaskSession(port: fault, library: fixture.library)
        let records = try CoreRecordSession(port: fixture.store, library: fixture.library, commandBuffer: tasks.commandBuffer)
        let workspace = CoreWorkspaceSession(tasks: tasks, records: records, objects: fixture.store, navigation: .init(boardSelection: .init()))
        let trash = try #require(workspace.trash), object = item.definition.reference.object
        tasks.beginEditing(item)
        let draft = try #require(tasks.activeEditDraft)
        draft.title = "Confirmed original edit"
        fault.beforeReply = {
            let current = try peer.readTaskDefinitionContent(.definition(object))
            let recycle = TaskLifecycleRequest(reference: fixture.request(), expected: current.definition.reference,
                revision: .fresh(), recycled: true, effectiveAt: try .init(Date()))
            guard case .committed = try peer.commitTaskLifecycle(recycle) else { throw TaskPersistenceError.unavailable }
            draft.body = "Only later input"
        }
        #expect(!tasks.save(draft) && tasks.hasPendingWrite)
        let expected = try trash.read(.object(object, kind: .task))
        let command = "/trash restore id:" + object.library.rawValue.uuidString + "/" + object.object.rawValue.uuidString
        tasks.commandDraft = command
        #expect(!workspace.submit(command))
        #expect(tasks.commandDraft == command && tasks.hasPendingWrite)
        #expect(try trash.read(.object(object, kind: .task)) == expected)
        tasks.commandDraft = "/task resolve"
        try #require(workspace.submit(tasks.commandDraft))
        #expect(!tasks.hasPendingWrite && tasks.recycling.holds(object))
        tasks.commandDraft = command
        try #require(workspace.submit(command))
        let active = try peer.readTaskDefinitionContent(.definition(object))
        #expect(!active.definition.isRecycled && active.definition.title == "Confirmed original edit")
        #expect(tasks.recycling.holds(object) && tasks.activeSharedDraft == nil)
        #expect(draft.body == "Only later input" && draft.shared.baseline == item.sharedDefinitionContent)
    }

    @Test(arguments: ["task", "resource"])
    func normalPreviewCloseDoesNotInheritTrashReturn(kind: String) async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), host = fixture.makeSession()
        _ = submit("/library create", host)
        await host.work?.value
        let workspace = try #require(host.workspace), trash = try #require(workspace.trash)
        let taskTitle = kind == "task" ? "Former" : "Normal"
        let resourceTitle = kind == "resource" ? "Former" : "Normal"
        try #require(submit("/task create " + taskTitle + " --body TaskBody", host))
        let file = try fixture.resourceFile()
        await importResource(resourceTitle, file: file, host: host, workspace: workspace)
        if kind == "task" { try #require(submit("/task recycle Former", host)) }
        else {
            _ = submit("/resource recycle Former", host)
            await workspace.resourceWork?.value
        }
        try #require(submit("/trash list --kind " + kind, host))
        await trash.work?.value
        let command = "/trash inspect Former --kind " + kind
        if kind == "resource" {
            _ = submit(command, host)
            await workspace.resourcePreviewWork?.value
        } else { try #require(submit(command, host)) }
        var old = try #require(workspace.currentTrashInspection)
        if kind == "task" {
            try await checkFailureAndLateReplacement(old, sourceFolder: file.deletingLastPathComponent(), host: host, workspace: workspace)
            try #require(submit(command, host))
            old = try #require(workspace.currentTrashInspection)
            _ = submit("/resource open Normal", host)
            await workspace.resourcePreviewWork?.value
            #expect(workspace.resourcePreview?.read?.snapshot.metadata.name == "Normal")
        } else {
            #expect(!submit("/content open Invalid --owner task", host))
            #expect(workspace.currentTrashInspection?.id == old.id)
            try #require(submit("/content open Normal --owner task", host))
            #expect(workspace.preview?.object.title == "Normal")
        }
        #expect(workspace.currentTrashInspection == nil)
        #expect(!workspace.invokeTrash(.back, input: .init(returnSource: old)))
        try #require(submit("/content close", host))
        #expect(workspace.navigation.selectedTab == (kind == "resource" ? .attachments : .allItems))
        #expect(trash.query?.kind?.rawValue == kind && trash.items.count == 1)
        try #require(submit("/library close", host))
    }

    private func checkFailureAndLateReplacement(_ source: CoreTrashInspection, sourceFolder: URL,
                                                host: OrdinaryLibraryWorkspaceSession, workspace: CoreWorkspaceSession) async throws {
        let invalid = sourceFolder.appendingPathComponent("Invalid.pdf")
        try Data("%PDF-invalid synthetic fixture".utf8).write(to: invalid)
        await importResource("Invalid", file: invalid, host: host, workspace: workspace)
        _ = submit("/resource open Invalid", host)
        await workspace.resourcePreviewWork?.value
        #expect(workspace.messageKey == "resources.preview.corrupt")
        #expect(workspace.currentTrashInspection?.id == source.id)
        #expect(host.commandBuffer.text == "/resource open Invalid")

        let store = try #require(workspace.objects as? TemporaryTaskStore)
        let resources = try #require(workspace.resources)
        let gate = ResourceStageBarrier(), port = ResourceSessionFaultPort(store)
        resources.replacePort(port)
        port.blockOpen(gate)
        defer { gate.release() }
        _ = submit("/resource open Normal", host)
        let oldWork = try #require(workspace.resourcePreviewWork)
        for _ in 0..<50 where !gate.entered { try await Task.sleep(for: .milliseconds(20)) }
        try #require(gate.entered)
        #expect(workspace.currentTrashInspection?.id == source.id)
        try #require(submit("/trash back", host))
        host.commandBuffer.text = "/trash find Later"
        gate.release()
        await oldWork.value
        #expect(workspace.navigation.selectedTab == .trash && !workspace.hasPreview)
        #expect(host.commandBuffer.text == "/trash find Later")
        await workspace.trash?.work?.value
    }

    @Test func pdfPaginationCarriesOnlyTheSameCurrentInspectionAndFixedVersion() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), host = fixture.makeSession()
        _ = submit("/library create", host)
        await host.work?.value
        let workspace = try #require(host.workspace), trash = try #require(workspace.trash)
        let text = try fixture.resourceFile()
        let pdf = text.deletingLastPathComponent().appendingPathComponent("Pages.pdf")
        try CoreOCRAdapterFixture.pdf([["ONE"], ["TWO"]]).write(to: pdf)
        await importResource("PageSource", file: pdf, host: host, workspace: workspace)
        _ = submit("/resource recycle PageSource", host)
        await workspace.resourceWork?.value
        try #require(submit("/trash find PageSource --kind resource", host))
        await trash.work?.value
        _ = submit("/trash inspect PageSource --kind resource", host)
        await workspace.resourcePreviewWork?.value
        let pageOne = try #require(workspace.resourcePreview)
        let firstTicket = try #require(workspace.currentTrashInspection)
        let fixed = try #require(pageOne.read?.content.reference)
        func open(_ page: Int) {
            workspace.invokeResource(.inspect, input: .init(reference: .fixed(fixed), page: page,
                previewID: pageOne.id, inspection: firstTicket.subject.tombstone))
        }
        open(3)
        await workspace.resourcePreviewWork?.value
        #expect(workspace.messageKey == "resources.preview.invalidPage")
        #expect(workspace.resourcePreview?.id == pageOne.id && workspace.currentTrashInspection?.id == firstTicket.id)
        open(2)
        await workspace.resourcePreviewWork?.value
        let secondTicket = try #require(workspace.currentTrashInspection)
        #expect(secondTicket.id != firstTicket.id && secondTicket.subject == firstTicket.subject)
        #expect(workspace.resourcePreview?.page == 2 && workspace.resourcePreview?.read?.content.reference == fixed)
        #expect(!workspace.invokeTrash(.back, input: .init(returnSource: firstTicket)))
        open(1)
        #expect(workspace.resourcePreviewWork == nil && workspace.resourcePreview?.page == 2)
        try #require(submit("/trash back", host))
        await trash.work?.value
        #expect(trash.query?.text.text == "PageSource" && trash.query?.kind == .resource)
        _ = submit("/trash inspect PageSource --kind resource", host)
        await workspace.resourcePreviewWork?.value
        _ = submit("/resource inspect-recycled PageSource --page 2", host)
        await workspace.resourcePreviewWork?.value
        #expect(workspace.resourcePreview?.page == 2 && workspace.currentTrashInspection == nil)
        try #require(submit("/content close", host))
        #expect(workspace.navigation.selectedTab == .attachments)
        try #require(submit("/library close", host))
    }

    private func importResource(_ title: String, file: URL, host: OrdinaryLibraryWorkspaceSession, workspace: CoreWorkspaceSession) async {
        _ = submit("/resource import --source \"\(file.path)\" --name " + title, host)
        await workspace.resourceWork?.value
    }

    private func submit(_ source: String, _ host: OrdinaryLibraryWorkspaceSession) -> Bool {
        OrdinaryLibraryWorkspaceFixture.submit(source, in: host)
    }
}

private final class TrashReadReplyGate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var count = 0
    var reads: Int { lock.withLock { count } }
    func counted() { lock.withLock { count += 1 } }
}

private struct TrashQueryFixturePort: TrashReadPort, DocumentObjectPersistencePort {
    let store: TemporaryTaskStore
    let gate: TrashReadReplyGate

    func readTrashPage(_ query: TrashQuery, limit: Int, scanLimit: Int, after: TrashCursor?) throws -> TrashReadPage {
        gate.counted()
        if query.text.text == "fail" { throw TaskPersistenceError.unavailable }
        if query.text.text == "late" {
            gate.entered.signal()
            guard gate.release.wait(timeout: .now() + 5) == .success else { throw TaskPersistenceError.unavailable }
        }
        return try store.readTrashPage(query, limit: 1, scanLimit: 5, after: after)
    }

    func readTrashTarget(_ target: TrashTarget) throws -> TrashListItem { try store.readTrashTarget(target) }
    func readObjectDocument(_ reference: ObjectRef) throws -> ObjectDocumentSnapshot? { try store.readObjectDocument(reference) }
    func readLocation(_ reference: ContentReference, position: BodyLocation.Position) throws -> LocatedDocumentSnapshot {
        try store.readLocation(reference, position: position)
    }
    func readBacklinks(to reference: ObjectRef) throws -> [RelationRef] { try store.readBacklinks(to: reference) }
}
