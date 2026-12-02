import ApplicationCore
import CoreContracts
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTabWorkspaceTests {
    @Test func currentTabNamesAndAliasesResolveOnlyAvailablePages() throws {
        let fixture = try CoreCalendarFixture(); defer { fixture.close() }
        let workspace = fixture.workspace, tabs = workspace.availableTabs
        #expect(!tabs.isEmpty && !tabs.contains(.settings) && !tabs.contains(.privacy))
        for tab in tabs {
            #expect(CoreTabAction.match(tab.rawValue, in: tabs) == tab)
            for language in ["en", "zh-Hans"] {
                let title = L10n.string(String.LocalizationValue(tab.coreTitleKeyName), locale: Locale(identifier: language))
                #expect(CoreTabAction.match(title, in: tabs) == tab)
            }
        }
        #expect(CoreTabAction.match("甘特图", in: tabs) == .gantt)
        #expect(CoreTabAction.match("files", in: tabs) == nil)
        #expect(CoreTabAction.match("files", in: [.attachments]) == .attachments)
        #expect(workspace.registry.action(for: CoreTabAction.actionID) == nil)
        workspace.tasks.commandDraft = "/go today"
        #expect(!workspace.tasks.submitCommand())
        #expect(workspace.tasks.commandDraft == "/go today" && workspace.navigation.selectedTab != .today)
    }

    @Test func switchingOffSearchCancelsALateOpenWhileKeepingTheOriginalQueryAndInput() async throws {
        let fixture = try CoreSearchFixture(); defer { fixture.close() }
        let task = try fixture.seedTask("Pending preview")
        let workspace = fixture.workspace, search = fixture.search
        await search.search("Pending preview", localeIdentifier: "en", immediately: true)?.value
        let snapshot = try #require(search.snapshot)
        let barrier = fixture.port.holdOpen(task.definition.reference.object)
        defer { barrier.release() }
        let opening = try #require(search.open(task.definition.reference.object))
        try await barrier.wait()
        workspace.restoreSearchInput("Input since the original query")
        #expect(search.isOpening && search.isPresented)
        #expect(workspace.retirePagePresentationForNavigation() == nil)
        workspace.navigation.revealTab(.today)
        barrier.release()
        await opening.value
        #expect(!workspace.hasPreview && !search.isOpening && !search.isPresented)
        #expect(search.snapshot?.id == snapshot.id && search.query == snapshot.query)
        #expect(workspace.navigation.selectedTab == .today && workspace.tasks.commandDraft == "Input since the original query")
    }

    @Test func retiringPreviewRetainsTheOnlyImageDraftAfterItsSaveFails() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let asset = try await fixture.importFile(fixture.file("page.png", fixture.image()), name: "Image for page switch")
        let images = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library, commandBuffer: fixture.task.session.commandBuffer,
            draftPersistence: .init(port: UnavailableDraftWrites()))
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), searchPort: fixture.task.store,
            resources: fixture.resources, imageEdits: images)
        try images.open(asset.content.reference)
        await images.work?.value
        await workspace.resourcePreviewWork?.value
        let draft = try #require(images.activeDraft)
        try images.append(.rotateClockwise90)
        draft.setField(.text, "Unique retained text")
        #expect(!(await images.flushDrafts()) && !draft.isDurable)
        #expect(workspace.resourcePreview?.reference.object == asset.metadata.reference.object)

        #expect(workspace.retirePagePresentationForNavigation() == nil)
        workspace.navigation.revealTab(.diary)
        #expect(workspace.resourcePreview == nil && images.activeDraft == nil)
        #expect(images.drafts[asset.content.reference] === draft)
        #expect(draft.operations == [.rotateClockwise90] && draft.field(.text) == "Unique retained text")
        try images.open(asset.content.reference)
        await images.work?.value
        await workspace.resourcePreviewWork?.value
        #expect(images.activeDraft === draft && !draft.isDurable)
    }

    @Test func aReadForAnImageEditorCannotRevealItsPreviewAfterAnotherPageIsChosen() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let asset = try await fixture.importFile(fixture.file("late-image.png", fixture.image()), name: "Late image source")
        let images = CoreImageEditSession(resources: fixture.resourcePort, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer)
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources, imageEdits: images)
        workspace.navigation.selectedTab = .attachments
        let barrier = fixture.resourcePort.holdVersion(asset.content.reference)
        defer { barrier.release() }
        try images.open(asset.content.reference)
        let reading = try #require(images.work)
        try await barrier.wait()
        try #require(!workspace.hasPreview && images.activeDraft == nil)
        #expect(workspace.retirePagePresentationForNavigation() == nil)
        workspace.navigation.revealTab(.diary)
        barrier.release()
        await reading.value
        await workspace.resourcePreviewWork?.value
        #expect(workspace.navigation.selectedTab == .diary)
        #expect(!workspace.hasPreview && images.activeDraft == nil)
        #expect(images.drafts[asset.content.reference] == nil)
    }

    private struct UnavailableDraftWrites: ImageEditDraftPersistencePort {
        func saveImageEditDraft(_ snapshot: ImageEditDraftSnapshot, expectedRevision: ImageEditDraftRevision?) throws -> ImageEditDraftWriteOutcome {
            throw TaskPersistenceError.unavailable
        }
        func readImageEditDraft(_ reference: ImageEditDraftRef) throws -> ImageEditDraftSnapshot? { nil }
        func listImageEditDrafts(limit: Int, after: ImageEditDraftID?) throws -> ImageEditDraftPage { throw TaskPersistenceError.unavailable }
        func removeImageEditDraft(_ request: ImageEditDraftRemoval) throws -> ImageEditDraftRemovalOutcome { throw TaskPersistenceError.unavailable }
    }
}
