import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreSmartCollectionTests {
    @Test func confirmedContentsRefreshSavedQueryWithoutRebasingTheTitleAndQueryDraft() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        try #require(f.workspace.submit("/record create \"Alpha source\" --title First"))
        try await f.command("/collection create-smart --title Saved --text Alpha --types record")
        await settled(f.collections)
        let draft = try #require(f.collections.activeDraft)
        let saved = draft.baseline
        #expect(f.collections.smartSearch?.session.items.count == 1)
        draft.title = "Unsaved title"; draft.query = criteria(f.workspace.library, "unsaved filter")
        #expect(!f.collections.canClose)
        try #require(f.workspace.submit("/record create \"Alpha later\" --title Second"))
        await settled(f.collections)
        #expect(f.collections.smartSearch?.session.items.count == 2)
        #expect(f.collections.smartSearch?.session.query == saved.query)
        #expect(draft.baseline == saved && draft.title == "Unsaved title" && draft.query?.text == "unsaved filter")

        let rejected = "/collection edit-query Saved --text beta --types record"
        f.workspace.tasks.commandDraft = rejected
        _ = f.workspace.tasks.submitCommand()
        await f.collections.work?.value
        #expect(f.workspace.tasks.commandDraft == rejected && f.collections.messageKey == "collections.dirty")
        draft.title = saved.title; draft.query = saved.query
        f.workspace.updateSearchLocale("zh-Hans")
        try await f.command(rejected)
        await settled(f.collections)
        #expect(f.collections.smartSearch?.session.items.isEmpty == true)
        #expect(f.collections.smartSearch?.session.query?.localeIdentifier == saved.query?.localeIdentifier)
        f.workspace.tasks.commandDraft = "/undo"; _ = f.workspace.tasks.submitCommand()
        await f.workspace.businessHistory?.work?.value
        await settled(f.collections)
        #expect(f.collections.smartSearch?.session.items.count == 2)
        #expect(f.collections.smartSearch?.session.query == saved.query)
    }

    @Test func recoveryUsesOriginalQueryAndPreservesLaterCreatorFields() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        f.workspace.navigation.selectedTab = .collections
        f.collections.creator.title = "Original"
        f.collections.creator.query = criteria(f.workspace.library, "frozen")
        f.port.mode = .lostReply
        _ = try f.collections.create("Original", fromCreator: true)
        f.collections.creator.title = "Later"
        f.collections.creator.query = criteria(f.workspace.library, "later text")
        await f.collections.work?.value
        let request = try #require(f.collections.pendingReferences.first)
        #expect(!f.collections.canClose && f.collections.smartSearch == nil)
        f.port.mode = .normal
        try f.collections.recover(request, retry: true)
        await settled(f.collections)
        #expect(f.collections.pendingReferences.isEmpty)
        #expect(f.collections.smartSearch?.snapshot.query?.text == "frozen")
        #expect(f.collections.creator.title == "Later" && f.collections.creator.query?.text == "later text")
        #expect(f.port.requests.count == 1 && !f.collections.canClose)
    }

    @Test(arguments: [false, true])
    func returnCannotNavigateAfterNewInputAndAnExplicitRetryReopensTheSameQuery(button: Bool) async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        try #require(f.workspace.submit("/record create Alpha --title Original"))
        let object = try f.base.task.store.readRecordTarget(.name("Original")).metadata.reference.object
        try await f.command("/collection create-smart --title Saved --text Alpha --types record")
        await settled(f.collections)
        let shown = try #require(f.collections.smartSearch)
        try #require(f.workspace.invokeCollection(.openResult, input: .init(searchSource: shown.session.source, searchResult: object)))
        await shown.session.pendingOperation?.value
        let ticket = try #require(f.workspace.currentSmartReturn)
        let old = try #require(f.workspace.preview)
        let held = f.port.holdTargetRead()
        defer { held.release() }
        let later = "/record create Later"
        f.workspace.tasks.commandDraft = button ? later : "/collection back-to-query"
        if button { _ = f.workspace.invokeCollection(.backToQuery, input: .init(returnTicket: ticket.id)) }
        else { _ = f.workspace.tasks.submitCommand() }
        try await held.wait()
        f.workspace.tasks.commandDraft = later
        f.workspace.tasks.reportFeedback("core.tasks.ready")
        held.release()
        await f.collections.work?.value
        #expect(f.workspace.preview === old && f.workspace.tasks.commandDraft == later)
        #expect(f.workspace.tasks.messageKey == "core.tasks.ready")
        #expect(f.workspace.currentSmartReturn?.id == ticket.id)
        _ = f.workspace.invokeCollection(.backToQuery, input: .init(returnTicket: ticket.id))
        await settled(f.collections)
        #expect(!f.workspace.hasPreview && f.workspace.navigation.selectedTab == .collections)
        #expect(f.collections.smartSearch?.snapshot.reference.object == ticket.collection)
        #expect(f.collections.smartSearch?.session.items.map(\.object.object) == [object])
        #expect(f.workspace.tasks.commandDraft == later)
    }

    @Test func pdfContinuationCarriesItsActualSmartSourceWhileIndependentOpenDoesNot() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let pdf = try await f.base.importFile(f.base.file("source.pdf", f.base.pdf()), name: "Pdf")
        try await f.command("/collection create-smart --title PDFs --types resource")
        await settled(f.collections)
        let shown = try #require(f.collections.smartSearch), object = pdf.metadata.reference.object
        try #require(f.workspace.invokeCollection(.openResult, input: .init(searchSource: shown.session.source, searchResult: object)))
        await shown.session.pendingOperation?.value
        let first = try #require(f.workspace.resourcePreview)
        let firstTicket = try #require(f.workspace.currentSmartReturn)
        #expect(first.page == 1 && first.searchSource == shown.session.source)
        _ = f.workspace.invokeResource(.open, input: .init(reference: .fixed(pdf.content.reference), page: 2, previewID: first.id))
        await f.workspace.resourcePreviewWork?.value
        let second = try #require(f.workspace.resourcePreview), secondTicket = try #require(f.workspace.currentSmartReturn)
        #expect(second.page == 2 && second.id != first.id && second.searchSource == first.searchSource)
        #expect(secondTicket.id != firstTicket.id && secondTicket.collection == firstTicket.collection)

        let ordinary = try #require(f.workspace.search)
        await ordinary.search("Pdf", localeIdentifier: "en", immediately: true)?.value
        shown.session.clear()
        _ = f.workspace.invokeResource(.open, input: .init(reference: .fixed(pdf.content.reference), page: 1, previewID: second.id))
        #expect(f.workspace.resourcePreview?.id == second.id && f.workspace.resourcePreviewWork == nil)
        #expect(f.workspace.currentSmartReturn?.id == secondTicket.id)
        _ = f.workspace.invokeResource(.open, input: .init(reference: .fixed(pdf.content.reference), page: 1))
        await f.workspace.resourcePreviewWork?.value
        #expect(f.workspace.resourcePreview?.page == 1 && f.workspace.resourcePreview?.searchSource == nil)
        #expect(f.workspace.currentSmartReturn == nil)
    }

    @Test func smartRefreshUsesTheRenderedQueryAndRejectsOldAndLateCallbacks() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        try await f.command("/collection create-smart --title First --types record")
        await settled(f.collections)
        let first = try #require(f.collections.smartSearch)
        try await f.command("/collection create-smart --title Second --types task")
        try await f.command("/collection open Second")
        await settled(f.collections)
        let second = try #require(f.collections.smartSearch), object = second.snapshot.reference.object
        try #require(first.snapshot.reference.object != object && second.snapshot.title == "Second")
        _ = f.workspace.invokeCollection(.refreshQuery, input: .init(target: .reference(first.snapshot.reference.object),
            searchSource: first.session.source))
        #expect(f.collections.work == nil && f.collections.smartSearch === second)

        let held = f.port.holdTargetRead()
        defer { held.release() }
        _ = f.workspace.invokeCollection(.refreshQuery, input: .init(target: .reference(object), searchSource: second.session.source))
        try await held.wait()
        f.workspace.navigation.selectedTab = .diary
        f.workspace.tasks.commandDraft = "/record create Later"
        held.release()
        await settled(f.collections)
        #expect(f.workspace.navigation.selectedTab == .diary && f.collections.smartSearch === second)
        #expect(f.workspace.tasks.commandDraft == "/record create Later")

        let opening = f.port.holdTargetRead()
        defer { opening.release() }
        f.workspace.tasks.commandDraft = "/collection open First"
        _ = f.workspace.tasks.submitCommand()
        try await opening.wait()
        #expect(f.workspace.navigation.selectedTab == .diary)
        f.workspace.tasks.commandDraft = "/record create Newer"
        opening.release()
        await settled(f.collections)
        #expect(f.workspace.navigation.selectedTab == .diary && f.collections.smartSearch === second)
        #expect(f.workspace.tasks.commandDraft == "/record create Newer")
    }

    @Test func refreshAcknowledgesTheActualQueryAndReportsUnavailableLabels() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let scope = LibraryScope(library: f.workspace.library)
        let other = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: scope)
        defer { try? other.close() }
        let reference = ObjectRevisionRef(object: .init(library: scope.library, object: .fresh()), revision: .fresh())
        let tag = try LibraryTag(reference: reference, name: "Filter")
        try commitTag(.create(tag), in: other, library: scope.library)
        try await f.command("/collection create-smart --title Filtered --tags tag:" + reference.object.object.rawValue.uuidString)
        await settled(f.collections)
        let t = try Instant(Date()), recycled = ObjectRevision.fresh()
        let remove = TagMutation.lifecycle(.init(expected: reference, newRevision: recycled, isRecycled: true, effectiveAt: t))
        try commitTag(remove, in: other, library: scope.library)

        let command = "/collection refresh-query Filtered"
        f.workspace.tasks.commandDraft = command
        _ = f.workspace.tasks.submitCommand()
        await settled(f.collections)
        #expect(f.collections.smartSearch?.session.phase == .unavailableTag)
        #expect(f.collections.messageKey == "content.search.unavailableTag" && f.workspace.tasks.commandDraft == command)

        let restore = TagMutation.lifecycle(.init(expected: .init(object: reference.object, revision: recycled),
            newRevision: .fresh(), isRecycled: false, effectiveAt: t))
        try commitTag(restore, in: other, library: scope.library)
        let held = f.port.holdQuery()
        defer { held.release() }
        _ = f.workspace.tasks.submitCommand()
        try await held.wait()
        #expect(f.workspace.tasks.commandDraft == command)
        f.workspace.tasks.commandDraft = "/record create Later"
        held.release()
        await settled(f.collections)
        #expect(f.workspace.tasks.commandDraft == "/record create Later" && f.collections.smartSearch?.session.phase == .empty)
        try await f.command(command)
        #expect(f.collections.messageKey == "content.search.empty")
    }

    @Test(arguments: [false, true])
    func hitCannotPresentAfterAwayAndBackOrAfterInputAtTheDecodedResourceCheck(resource: Bool) async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let object: ObjectRef
        if resource {
            let pdf = try await f.base.importFile(f.base.file("hit.pdf", f.base.pdf()), name: "Source")
            object = pdf.metadata.reference.object
        } else {
            try #require(f.workspace.submit("/record create Alpha --title Source"))
            object = try f.base.task.store.readRecordTarget(.name("Source")).metadata.reference.object
        }
        try await f.command("/collection create-smart --title Saved --types " + (resource ? "resource" : "record"))
        await settled(f.collections)
        let result = try #require(f.collections.smartSearch)
        let held = resource ? f.port.holdVerification() : f.port.holdHit()
        defer { held.release() }
        try #require(f.workspace.invokeCollection(.openResult, input: .init(searchSource: result.session.source, searchResult: object)))
        try await held.wait()
        if !resource {
            f.workspace.navigation.selectedTab = .diary
            f.workspace.navigation.selectedTab = .collections
        }
        f.workspace.tasks.commandDraft = "/record create Later"
        f.workspace.tasks.reportFeedback("core.tasks.ready")
        held.release()
        await result.session.pendingOperation?.value
        #expect(!f.workspace.hasPreview && f.workspace.resourcePreviewWork == nil)
        #expect(f.workspace.navigation.selectedTab == .collections && f.workspace.tasks.commandDraft == "/record create Later")
        #expect(f.workspace.tasks.messageKey == "core.tasks.ready" && result.session.phase == .results)
    }

    @Test func smartGalleryMovesWithinItsResultAndCannotBorrowAnOrdinaryGallery() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let bytes = try f.base.image()
        let a = try await f.base.importFile(f.base.file("a.png", bytes), name: "Image A")
        let b = try await f.base.importFile(f.base.file("b.png", bytes), name: "Image B")
        try await f.command("/collection create-smart --title Images --types resource")
        await settled(f.collections)
        let shown = try #require(f.collections.smartSearch), first = try #require(shown.session.items.first)
        try #require(f.workspace.invokeCollection(.openResult, input: .init(searchSource: shown.session.source,
            searchResult: first.object.object)))
        await shown.session.pendingOperation?.value
        await f.workspace.imageViewer.work?.value
        let ticket = try #require(f.workspace.currentSmartReturn)
        _ = f.workspace.invokeImageView(.next)
        await f.workspace.imageNavigationWork?.value; await f.workspace.resourcePreviewWork?.value
        let second = try #require(f.workspace.resourcePreview)
        let next = try #require(f.workspace.currentSmartReturn)
        #expect(second.reference.object != first.object.object && second.searchSource == shown.session.source)
        #expect(Set(f.workspace.imageViewer.gallery?.references ?? []) == [a.content.reference, b.content.reference])
        #expect(next.collection == ticket.collection && next.id != ticket.id)

        let ordinary = try #require(f.workspace.search)
        await ordinary.search("Image", localeIdentifier: "en", immediately: true)?.value
        shown.session.clear()
        _ = f.workspace.invokeImageView(.previous)
        await f.workspace.imageNavigationWork?.value
        #expect(f.workspace.resourcePreview?.id == second.id)
        #expect(f.workspace.imageViewer.messageKey == "image.viewer.galleryUnavailable")
    }

    @Test func clipboardPublicationRefreshesTheVisibleQueryOnlyAfterItIsConfirmed() async throws {
        let f = try CoreClipboardTextFixture(); defer { f.close() }
        let collections = CoreCollectionsSession(port: f.base.task.store, library: f.workspace.library,
            commandBuffer: f.workspace.tasks.commandBuffer)
        f.workspace.installCollections(collections)
        let source = try f.observe("Paper notice from the clipboard")
        let create = "/collection create-smart --title Clipboard --text Payload --types record"
        f.workspace.tasks.commandDraft = create
        _ = f.workspace.tasks.submitCommand()
        await settled(collections)
        try #require(f.workspace.navigation.selectedTab == .collections && f.workspace.tasks.commandDraft.isEmpty)
        let initial = try #require(collections.smartSearch)
        #expect(initial.session.phase == .empty)

        f.port.set(.losePublish)
        f.workspace.tasks.commandDraft = "/clipboard retain-record --observation \(source.id) --name Payload"
        _ = f.workspace.tasks.submitCommand()
        await f.records.work?.value
        let stored = try f.base.task.store.readRecordTarget(.name("Payload"))
        #expect(collections.smartSearch === initial && initial.session.items.isEmpty)
        #expect(f.records.messageKey == "clipboard.retention.uncertain")

        f.port.set(.normal)
        let ref = try #require(f.records.rows.first?.input.reference)
        f.workspace.tasks.commandDraft = "/clipboard record-resolve --request \(ref.request.rawValue) --invocation \(ref.invocation.rawValue)"
        _ = f.workspace.tasks.submitCommand()
        await f.records.work?.value
        await settled(collections)
        let refreshed = try #require(collections.smartSearch)
        #expect(refreshed !== initial && refreshed.session.items.map(\.object.object) == [stored.metadata.reference.object])
        #expect(f.workspace.navigation.selectedTab == .collections && f.workspace.tasks.commandDraft.isEmpty)
        #expect(f.base.records.refresh())
        #expect(collections.smartSearch === refreshed && f.port.publishCalls == 1)
    }

    @Test(arguments: [false, true])
    func ordinaryCollectionHitMustKeepItsExactRevisionAndTagPredicate(replaceQuery: Bool) async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let library = f.workspace.library
        let other = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: library))
        defer { try? other.close() }
        try await f.command("/collection create-smart --title Saved --text Before --types record")
        await settled(f.collections)
        let original = try #require(f.collections.smartSearch?.snapshot)
        let tag = try LibraryTag(reference: .init(object: .init(library: library, object: .fresh()), revision: .fresh()), name: "Scope")
        try commitTag(.create(tag), in: other, library: library)
        let link = TagMembership(tag: tag.reference.object, member: .init(object: original.reference.object, kind: .collection),
            id: .fresh(), revision: .fresh(), isLinked: true)
        try commitTag(.membership(.init(tag: tag.reference, expectedRevision: nil, proposed: link)), in: other, library: library)

        f.workspace.navigation.selectedTab = .diary
        let search = try #require(f.workspace.search)
        let criteria = ContentSearchQuery(library: library, text: "Saved", localeIdentifier: "en_US",
            types: [.collection], directTags: [tag.reference.object])
        await search.search(criteria, immediately: true)?.value
        #expect(search.items.first?.object == original.reference)
        let datedLookup = f.port.holdTargetRead(beforeLookup: true)
        defer { datedLookup.release() }
        let command = "/search open Saved"
        f.workspace.tasks.commandDraft = command
        _ = f.workspace.tasks.submitCommand()
        try await datedLookup.wait()
        try changeCapturedCollection(original, query: replaceQuery, tag: tag, link: link, in: other)
        datedLookup.release()
        await search.pendingOperation?.value
        #expect(search.phase == .stale && f.workspace.tasks.commandDraft == command)
        #expect(f.workspace.navigation.selectedTab == .diary && f.collections.activeDraft?.baseline == original)

        let current = try #require(try other.readCollection(original.reference.object))
        #expect((current.reference != original.reference) == replaceQuery)
        let freshCriteria = replaceQuery ? criteria : ContentSearchQuery(library: library, text: "Saved", localeIdentifier: "en_US")
        await search.search(freshCriteria, immediately: true)?.value
        let lateLookup = f.port.holdTargetRead()
        defer { lateLookup.release() }
        try #require(f.workspace.invokeSearch(.open, input: .init(object: current.reference.object, source: search.source)))
        try await lateLookup.wait()
        f.workspace.tasks.commandDraft = "/record create Later"
        f.workspace.tasks.reportFeedback("core.tasks.ready")
        lateLookup.release()
        await f.collections.work?.value
        #expect(f.workspace.navigation.selectedTab == .diary && f.workspace.tasks.commandDraft == "/record create Later")
        #expect(f.workspace.tasks.messageKey == "core.tasks.ready")

        try #require(f.workspace.invokeSearch(.open, input: .init(object: current.reference.object, source: search.source)))
        await search.pendingOperation?.value
        await settled(f.collections)
        #expect(f.workspace.navigation.selectedTab == .collections && f.collections.smartSearch?.snapshot == current)
        #expect(f.workspace.tasks.commandDraft == "/record create Later")
    }

    @Test func ordinaryCollectionOpenCannotTakeThePageAfterTheFirstReadWhenTheTabReturned() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        try #require(f.workspace.submit("/record create Prior --title Earlier"))
        let record = try f.base.task.store.readRecordTarget(.name("Earlier"))
        try await f.command("/collection create-smart --title Saved --types record")
        await settled(f.collections)
        let object = try #require(f.collections.smartSearch?.snapshot.reference.object)
        let search = try #require(f.workspace.search)
        await search.search("Saved", localeIdentifier: "en_US", immediately: true)?.value
        try #require(f.workspace.open(.current(record.metadata.reference.object), position: .object))
        let preview = try #require(f.workspace.preview), initialTab = f.workspace.navigation.tabGeneration
        let held = f.base.searchPort.holdOpen(object)
        defer { held.release() }
        let input = CoreSearchActionInput(object: object, source: search.source)
        try #require(f.workspace.invokeSearch(.open, input: input))
        try await held.wait()
        #expect(f.workspace.preview === preview && f.collections.work == nil)
        f.workspace.navigation.revealTab(.attachments)
        f.workspace.navigation.revealTab(.diary)
        f.workspace.tasks.reportFeedback("core.tasks.ready")
        held.release()
        await search.pendingOperation?.value
        #expect(f.workspace.navigation.selectedTab == .diary && f.workspace.navigation.tabGeneration != initialTab)
        #expect(f.workspace.preview === preview && f.collections.work == nil && f.workspace.tasks.messageKey == "core.tasks.ready")

        try #require(f.workspace.invokeSearch(.open, input: input))
        await search.pendingOperation?.value
        await settled(f.collections)
        #expect(f.workspace.preview == nil && f.workspace.navigation.selectedTab == .collections)
        #expect(f.collections.smartSearch?.snapshot.reference.object == object)
    }

    private func criteria(_ library: LibraryID, _ text: String) -> ContentSearchQuery {
        .init(library: library, text: text, localeIdentifier: "en_US", types: [.record])
    }
    private func commitTag(_ mutation: TagMutation, in store: TemporaryTaskStore, library: LibraryID) throws {
        let ref = CommitRequestRef(library: library, invocation: .fresh(), request: .fresh())
        guard case .committed = try store.commitTag(.init(reference: ref, mutation: mutation)) else {
            throw LibraryTagError.unavailable
        }
    }
    private func changeCapturedCollection(_ original: CollectionSnapshot, query: Bool, tag: LibraryTag,
                                          link: TagMembership, in store: TemporaryTaskStore) throws {
        let library = original.reference.object.library
        if query {
            let revised = try CollectionSnapshot(reference: .init(object: original.reference.object, revision: .fresh()), title: original.title,
                createdAt: original.createdAt, modifiedAt: original.modifiedAt,
                contents: .smart(.init(library: library, text: "Updated", localeIdentifier: try #require(original.query?.localeIdentifier), types: [.record])))
            let request = LocalCollectionRequest(reference: .init(library: library, invocation: .fresh(), request: .fresh()),
                mutation: .replace(revised, expectedRevision: original.reference.revision))
            guard case .committed = try store.commitCollection(request) else { throw CoreCollectionFailure.invalidInput }
        } else {
            let removed = TagMembership(tag: link.tag, member: link.member, id: link.id, revision: .fresh(), isLinked: false)
            try commitTag(.membership(.init(tag: tag.reference, expectedRevision: link.revision, proposed: removed)), in: store, library: library)
        }
    }
    private func settled(_ collections: CoreCollectionsSession) async {
        await collections.work?.value
        await collections.smartReload?.value
        await collections.work?.value
        await collections.smartSearch?.session.pendingOperation?.value
    }
}
