import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Testing
@testable import AreaChain
import LocalData

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreSearchActionTests {
    @Test func filteredCommandAndOrdinaryTypingKeepCriteriaUntilExplicitReset() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        _ = try f.seedTask("needle unrelated")
        let record = try f.seedRecord("Tagged", body: "needle own")
        let object = record.metadata.reference.object
        let (tag, _) = try CoreSearchFixture.tag("Scoped label", kind: .record, object: object, in: f.task.store)
        let source = #"/search query --types record --tags "Scoped label""#
        try #require(f.command(source))
        try await f.settle()
        #expect(f.search.query?.directTags == [tag.reference.object])
        #expect(f.search.items.first?.locations == [.object])
        #expect(f.task.session.commandDraft.isEmpty)
        f.task.session.commandDraft = "needle"
        try await f.settle()
        #expect(f.search.query?.types == [.record] && f.search.query?.directTags == [tag.reference.object])
        #expect(f.search.items.map(\.object.object) == [object])
        f.task.session.commandDraft = ""
        try await f.settle()
        #expect(f.search.items.first?.locations == [.object] && f.search.query?.hasFilters == true)
        let unsupported = #"/search query needle --types task | search tasks | task complete"#
        #expect(!f.command(unsupported))
        #expect(f.task.session.commandDraft == unsupported && f.workspace.pipeline.runID == nil)
        #expect(try f.task.store.listPipelineRuns(limit: 10, before: nil).isEmpty)
        try #require(f.command("/search query needle"))
        try await f.settle()
        #expect(f.search.query?.hasFilters == false && f.search.items.count == 2)
    }

    @Test(arguments: [false, true])
    func filteredResourceRechecksCurrentMembershipAfterPreviewReadBeforePresentation(laterInput: Bool) async throws {
        let f = try CoreResourceWorkspaceFixture(); defer { f.close() }
        let previous = try await f.importFile(f.file("previous.png", f.image()), name: "Previous")
        let candidate = try await f.importFile(f.file("next.png", f.image()), name: "Next")
        let target = candidate.metadata.reference.object
        let (tag, edge) = try CoreSearchFixture.tag("Scope", kind: .resource, object: target, in: f.task.store)
        try #require(f.command("/search query --types resource --tags tag:" + tag.reference.object.object.rawValue.uuidString))
        let search = try #require(f.workspace.search)
        await search.pendingOperation?.value
        let previousRead = try f.task.store.openResource(.fixed(previous.content.reference))
        f.workspace.presentResourcePreview(.init(reference: .fixed(previous.content.reference), page: 1, read: previousRead), fromSearch: false)
        let priorPresentation = try #require(f.workspace.resourcePreview?.id)
        let pause = f.resourcePort.holdOpen(target)
        defer { pause.release() }
        let input = "/search open id:" + target.library.rawValue.uuidString + "/" + target.object.rawValue.uuidString
        try #require(f.command(input))
        try await pause.wait()
        let opening = search.pendingOperation, previewWork = f.workspace.resourcePreviewWork
        #expect(f.workspace.resourcePreview?.id == priorPresentation)
        let external = try TemporaryTaskStore(temporaryRoot: f.task.root, scope: .init(library: target.library))
        defer { try? external.close() }
        let unlinked = TagMembership(tag: edge.tag, member: edge.member, id: edge.id, revision: .fresh(), isLinked: false)
        let receipt = try external.commitTag(.init(reference: f.task.request(),
            mutation: .membership(.init(tag: tag.reference, expectedRevision: edge.revision, proposed: unlinked))))
        guard case .committed = receipt else { Issue.record("Expected external tag unlink"); return }
        let newer = "/record create \"Later text\""
        if laterInput {
            f.task.session.commandDraft = newer
            f.task.session.reportFeedback("core.tasks.ready")
        }
        pause.release()
        await previewWork?.value
        await opening?.value
        await Task.yield()
        #expect(f.workspace.resourcePreview?.id == priorPresentation)
        if laterInput {
            #expect(f.task.session.commandDraft == newer && f.task.session.messageKey == "core.tasks.ready")
        } else {
            #expect(search.phase == .stale && f.task.session.commandDraft == input)
        }
    }

    @Test func ordinaryInputFindsTheUnloaded201stObjectAndMergesOwnTitleBodyAndTableWithoutWriting() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        for index in 0..<201 { _ = try f.seedTask("Item [\(index)]", body: "CorpusTerm body") }
        let record = try f.seedRecord("CorpusTerm record", body: "CorpusTerm body", table: "CorpusTerm cell")
        try f.task.session.refresh()
        #expect(f.task.session.items.count == 100)
        let first = try f.task.store.listTasks(limit: 200)
        let last = try f.task.store.listTasks(limit: 200, after: try #require(first.next))
        let target = try #require(last.items.first)
        #expect(!f.task.session.items.contains { $0.occurrence.reference == target.occurrence.reference })
        f.workspace.navigation.selectedTab = .diary
        f.task.session.query = "old task filter"; f.records.query = "old record filter"
        f.workspace.updateSearchLocale("en_US_POSIX")
        let before = try f.sourceFiles()
        f.task.session.commandDraft = target.definition.title
        try await f.settle()
        #expect(f.search.items.map { $0.object.object } == [target.definition.reference.object])
        f.task.session.commandDraft = "CorpusTerm"
        try await f.settle()
        let snapshot = try #require(f.search.snapshot)
        #expect(snapshot.knownCount == 202)
        let merged = try #require(snapshot.hit(for: record.metadata.reference.object))
        #expect(merged.locations.count == 3)
        #expect(merged.locations.contains { if case .body(let location) = $0, case .tableCell = location.position { return true }; return false })
        let queries = f.port.recordedRequests.count
        while f.search.next != nil { await f.search.loadMore(from: f.search.source)?.value }
        #expect(f.search.items.count == 202 && Set(f.search.items.map { $0.object.object }).count == 202)
        #expect(f.port.recordedRequests.count == queries)
        #expect(f.task.session.query == "old task filter" && f.records.query == "old record filter")
        #expect(try f.sourceFiles() == before)
        #expect(f.port.mainThreadReads == 0)
    }

    @Test func referencedTargetTitleDoesNotMatchItsSourceAndMetadataOnlyTasksDoNotInventDocuments() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let target = try f.seedTask("UniqueTarget")
        let record = try f.seedRecord("Source", body: "own body")
        #expect(f.records.documentCommand(record, operation: .insertReference(.current(target.definition.reference.object), before: nil),
            command: f.records.commandBuffer.capture("")))
        f.task.session.commandDraft = "UniqueTarget"
        try await f.settle()
        #expect(f.search.items.map { $0.object.object } == [target.definition.reference.object])
        let object = ObjectRef(library: f.task.library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "NoBodyTask", kind: .oneTime)
        let occurrence = try TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh())
        try f.task.store.createTask(definition, occurrence: occurrence)
        f.task.session.commandDraft = "NoBodyTask"
        try await f.settle()
        #expect(f.search.items.first?.documentVersion == nil)
        await f.search.open(object)?.value
        #expect(f.workspace.metadataPreview?.object.object == object)
        #expect(f.workspace.preview == nil && f.workspace.hasPreview)
        #expect(f.task.session.editing == nil && f.task.session.editDrafts.isEmpty)
        f.workspace.invokePreviewClose()
        #expect(!f.workspace.hasPreview && f.search.isPresented)
    }

    @Test(arguments: [CoreSearchOperation.next, .open, .clear])
    func UIControlsNeverConsumeAnotherUnsubmittedCommand(operation: CoreSearchOperation) async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        for index in 0..<(operation == .next ? 51 : 1) { _ = try f.seedTask("foo [\(index)]") }
        f.task.session.commandDraft = "foo"; try await f.settle()
        let oldSource = f.search.source, hit = try #require(f.search.items.first)
        let input = "/record create \"unique input\" --title Future"
        f.task.session.commandDraft = input
        #expect(!f.workspace.invokeSearch(operation, input: .init(object: hit.object.object, location: hit.locations.first, source: oldSource)))
        #expect(f.task.session.commandDraft == input)
        let current = f.search.source
        #expect(f.workspace.invokeSearch(operation, input: .init(object: hit.object.object, location: hit.locations.first, source: current)))
        let work = f.search.pendingOperation
        await work?.value; await Task.yield()
        #expect(f.task.session.commandDraft == input)
    }

    @Test func explicitSearchCommandsConsumeOnlyTheirOwnInputAndIdleCancelDoesNotBlockClose() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        #expect(f.command("/search cancel"))
        #expect(f.task.session.commandDraft.isEmpty && f.workspace.prepareToClose())
        _ = try f.seedTask("needle")
        #expect(f.command("/search query needle"))
        let searchWork = f.search.pendingOperation
        await searchWork?.value; await Task.yield()
        #expect(f.task.session.commandDraft == "needle" && f.search.items.count == 1)
        let object = try #require(f.search.items.first?.object.object)
        let reference = "id:" + object.library.rawValue.uuidString + "/" + object.object.rawValue.uuidString
        #expect(f.command("/search open " + reference))
        let opening = f.search.pendingOperation
        await opening?.value; await Task.yield()
        #expect(f.workspace.preview?.object.owner.object == object)
        #expect(f.task.session.commandDraft == "needle")
        #expect(f.command("/content close"))
        #expect(!f.workspace.hasPreview && f.search.isPresented)
        #expect(f.task.session.commandDraft == "needle")
        #expect(f.command("/search clear"))
        #expect(f.task.session.commandDraft.isEmpty && !f.workspace.hasPreview)
    }

    @Test func recordDraftAndANewerSearchInputSurviveTheOldTaskRequestAcknowledgement() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let record = try f.seedRecord("Record", body: "body")
        #expect(f.records.open(record.metadata.reference.object))
        let draft = try #require(f.records.activeDraft)
        draft.title = "unique record draft"
        f.task.port.behavior = .loseReply
        #expect(!f.command("/task create Waiting --body needle"))
        let original = try #require(f.task.session.pendingRequest)
        f.task.session.commandDraft = "needle"
        try await f.settle()
        #expect(f.task.session.invoke(.resolve))
        #expect(f.task.session.pendingRequest == nil)
        #expect(f.task.port.requests.last?.reference == original.reference)
        #expect(f.task.session.commandDraft == "needle")
        #expect(f.records.activeDraft === draft && draft.title == "unique record draft")
        #expect(f.search.isPresented && f.search.items.count == 1)
    }
}
