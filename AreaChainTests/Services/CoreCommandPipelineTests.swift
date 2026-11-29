import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreCommandPipelineTests {
    @Test func preflightRejectsMissingFilterAmbiguousInputsAndOversizedSourceWithoutSearchOrWrite() throws {
        let f = try CoreSearchFixture(durablePipeline: false); defer { f.close() }
        _ = try f.seedTask("prepare task")
        let oversized = "/" + Array(repeating: "search tasks", count: CommandBinder.maximumSteps + 1).joined(separator: " | ")
        for source in ["/search query prepare | task complete", "/search tasks", "/task complete",
                       "/search query prepare | search tasks | task complete @current", oversized] {
            #expect(!f.command(source))
            #expect(f.task.session.commandDraft == source)
        }
        #expect(f.port.recordedRequests.isEmpty && f.task.port.requests.isEmpty && f.workspace.pipeline.phase == .idle)
    }

    @Test func threeStepsCompleteOneTaskInMixedResultsAndKeepTheOriginalActionContract() async throws {
        let f = try CoreSearchFixture(durablePipeline: false); defer { f.close() }
        let task = try f.seedTask("prepare item", body: "literal | /task complete unwanted")
        let record = try f.seedRecord("prepare record", body: "record body")
        let other = try f.seedTask("unwanted")
        let source = command("prepare")
        try #require(f.command(source))
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.pipeline.phase == .completed && f.workspace.pipeline.completedSteps == 3)
        #expect(f.task.session.commandDraft.isEmpty && f.search.snapshot == nil)
        #expect(f.port.recordedRequests.map(\.query.text) == ["prepare"])
        let request = try #require(f.task.port.requests.first)
        #expect(f.task.port.requests.count == 1)
        guard case .state(let edit) = request.mutation else { Issue.record("Expected the original state mutation"); return }
        #expect(edit.reference == task.occurrence.reference)
        #expect(edit.completionTarget == .init(definition: task.definition.reference.revision, document: task.document.revision))
        let completed = try f.task.store.readTask(task.occurrence.reference)
        let unaffected = try f.task.store.readTask(other.occurrence.reference)
        let preserved = try f.task.store.readRecord(record.metadata.reference.object)
        #expect(completed?.occurrence.state == .completed && unaffected == other && preserved == record)
        try #require(f.command(source))
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.pipeline.messageKey == "core.pipeline.noChange")
        let unchanged = try f.task.store.readTask(task.occurrence.reference)
        #expect(unchanged == completed && unchanged?.occurrence.facts.count == 1)
        try #require(f.command("/task complete unwanted"))
        let direct = try f.task.store.readTask(other.occurrence.reference)
        #expect(direct?.occurrence.state == .completed)
    }

    @Test func filterChecksBeyondTheFirstPageAndDistinguishesEmptyAmbiguousAndPartialResults() async throws {
        let f = try CoreSearchFixture(durablePipeline: false); defer { f.close() }
        _ = try f.seedRecord("records only", body: "body")
        let task = try f.seedTask("same term first")
        let external = try TemporaryTaskStore(temporaryRoot: f.task.root, scope: .init(library: f.task.library))
        defer { try? external.close() }
        let last = try fixedTask(library: f.task.library, title: "same term last")
        _ = try external.commit(.init(reference: f.task.request(), mutation: .create(last)))
        for index in 0..<55 { _ = try f.seedRecord("same term record \(index)", body: "body") }
        let mixed = try external.search(.init(query: .init(library: f.task.library, text: "same term")), cancellation: .init())
        #expect(mixed.knownCount == 57)
        let first = try mixed.page(query: mixed.query, limit: 50)
        #expect(!first.items.contains { $0.object.object == last.definition.reference.object })
        for (query, message) in [("records only", "core.pipeline.noTask"), ("same term", "core.pipeline.multipleTasks")] {
            try #require(f.command(command(query)))
            await f.workspace.pipeline.work?.value
            #expect(f.workspace.pipeline.phase == .failed && f.workspace.pipeline.messageKey == message)
        }
        f.port.useBudget(.init(maxObjects: 1))
        try #require(f.command(command("same term")))
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.pipeline.phase == .failed && f.workspace.pipeline.messageKey == "content.search.partial")
        let current = try f.task.store.readTask(task.occurrence.reference)
        #expect(f.task.port.requests.isEmpty && current == task)
    }

    @Test func cancellationAndLaterSameTextDoNotRepeatOrConsumeANewInputGeneration() async throws {
        let f = try CoreSearchFixture(durablePipeline: false); defer { f.close() }
        let item = try f.seedTask("prepare item")
        let source = command("prepare"), cancelled = f.port.holdSearch("prepare")
        try #require(f.command(source))
        try await cancelled.wait()
        #expect(!f.task.session.submitCommand() && !f.workspace.checkCanClose())
        try #require(f.command("/pipeline status"))
        #expect(f.workspace.messageKey == "core.pipeline.running")
        try #require(f.command("/pipeline cancel"))
        #expect(f.workspace.pipeline.phase == .stopping)
        cancelled.release()
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.pipeline.phase == .cancelled && f.task.port.requests.isEmpty)
        let current = try f.task.store.readTask(item.occurrence.reference)
        #expect(current == item)

        let succeeding = f.port.holdSearch("prepare")
        try #require(f.command(source))
        try await succeeding.wait()
        f.task.session.commandDraft = source
        #expect(!f.task.session.submitCommand())
        succeeding.release()
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.pipeline.phase == .completed && f.task.session.commandDraft == source)
        #expect(f.port.recordedRequests.count == 2 && f.task.port.requests.count == 1)
    }

    @Test(arguments: [false, true])
    func replacingPortOrHandlerNeverRetargetsAnInFlightRun(replacePort: Bool) async throws {
        let f = try CoreSearchFixture(durablePipeline: false); defer { f.close() }
        let item = try f.seedTask("prepare task"), barrier = f.port.holdSearch("prepare")
        let source = command("prepare")
        try #require(f.command(source))
        try await barrier.wait()
        if replacePort { f.workspace.replaceSearchPort(f.port) }
        else { f.workspace.registry.register(CoreTaskAction(.complete, session: f.task.session)) }
        barrier.release()
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.pipeline.phase == .failed && f.workspace.pipeline.messageKey == "core.pipeline.sessionChanged")
        #expect(f.task.session.commandDraft == source && f.task.port.requests.isEmpty)
        let current = try f.task.store.readTask(item.occurrence.reference)
        #expect(current == item)
    }

    @Test func staleControlFromAPreviousRunCannotStopOrRecoverTheCurrentRun() async throws {
        let f = try CoreSearchFixture(durablePipeline: false); defer { f.close() }
        let item = try f.seedTask("prepare task"), source = command("prepare")
        let firstBarrier = f.port.holdSearch("prepare")
        try #require(f.command(source))
        try await firstBarrier.wait()
        let previous = try #require(f.workspace.pipeline.runID)
        f.workspace.invokePipelineControl(.cancel, run: previous)
        firstBarrier.release()
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.pipeline.phase == .cancelled && f.task.port.requests.isEmpty)

        f.task.port.behavior = .failBeforeCommit
        let nextBarrier = f.port.holdSearch("prepare")
        try #require(f.command(source))
        try await nextBarrier.wait()
        let current = try #require(f.workspace.pipeline.runID)
        #expect(current != previous)
        f.workspace.invokePipelineControl(.cancel, run: previous)
        #expect(f.workspace.pipeline.phase == .running && f.workspace.messageKey == "core.pipeline.running")
        nextBarrier.release()
        await f.workspace.pipeline.work?.value
        let pending = try #require(f.task.session.pendingRequest)
        #expect(pending.reference.invocation == current && f.workspace.pipeline.phase == .unknown)
        for operation in [CorePipelineControlOperation.resolve, .retry] {
            let action = f.workspace.registry.action(for: .init(operation.rawValue)) as? CorePipelineControlAction
            let registered = try #require(action)
            let result = try registered.invoke(expectedRun: previous)
            #expect(!result.success)
        }
        #expect(f.task.port.requests == [pending] && f.workspace.pipeline.request == pending.reference)
        try #require(f.command("/pipeline retry"))
        let stored = try f.task.store.readTask(item.occurrence.reference)
        #expect(stored?.occurrence.state == .completed && f.task.port.requests == [pending, pending])
    }

    @Test(arguments: [false, true])
    func primitiveBodyEditBeforeTargetReadOrInsideTheCommitWindowStopsCompletion(afterTargetRead: Bool) async throws {
        let f = try CoreSearchFixture(durablePipeline: false); defer { f.close() }
        let item = try f.seedTask("prepare item", body: "original")
        let second = try TemporaryTaskStore(temporaryRoot: f.task.root, scope: .init(library: f.task.library))
        defer { try? second.close() }
        let first = try #require(item.document.blocks.first)
        let edit = { _ = try second.applyDocument([.replaceText(first.id, "new body")], context:
            .init(owner: item.document.owner, expectedRevision: item.document.revision, newRevision: .fresh())) }
        let barrier = f.port.holdSearch("prepare"), source = command("prepare")
        try #require(f.command(source))
        try await barrier.wait()
        if afterTargetRead { f.task.port.afterNextTargetRead(edit) }
        else { try edit() }
        barrier.release()
        await f.workspace.pipeline.work?.value
        #expect(f.workspace.pipeline.phase == .failed && f.task.session.commandDraft == source)
        let stored = try f.task.store.readTask(item.occurrence.reference)
        let current = try #require(stored)
        #expect(current.occurrence == item.occurrence && current.definition == item.definition && current.document != item.document)
        if afterTargetRead {
            let request = try #require(f.task.port.requests.first)
            let receipt = try f.task.store.resolve(request.reference)
            #expect(receipt == nil)
        } else { #expect(f.task.port.requests.isEmpty) }
    }

    @Test(arguments: [CoreTaskFaultPort.Behavior.failBeforeCommit, .loseReply, .wrongCompletionOutcome])
    func unresolvedWriteRetainsOriginalRequestAndOnlyPipelineControlsMaySettleIt(behavior: CoreTaskFaultPort.Behavior) async throws {
        let f = try CoreSearchFixture(durablePipeline: false); defer { f.close() }
        let item = try f.seedTask("prepare item")
        let source = command("prepare")
        f.task.port.behavior = behavior
        try #require(f.command(source))
        await f.workspace.pipeline.work?.value
        let pending = try #require(f.task.session.pendingRequest)
        #expect(f.workspace.pipeline.phase == .unknown && f.workspace.pipeline.request == pending.reference)
        #expect(f.task.session.commandDraft == source && !f.workspace.checkCanClose() && !f.task.session.hasStandalonePendingWrite)
        for legacy in ["/task resolve", "/task retry", "/task reconnect", "/task complete \"prepare item\""] { #expect(!f.command(legacy)) }
        #expect(f.task.port.requests == [pending] && f.task.session.pendingRequest == pending)
        #expect(!f.command("/pipeline cancel"))
        if behavior == .failBeforeCommit {
            #expect(!f.command("/pipeline resolve") && f.workspace.pipeline.messageKey == "core.pipeline.notRecorded")
            try #require(f.command("/pipeline retry"))
            #expect(f.task.port.requests == [pending, pending])
        } else {
            try #require(f.command("/pipeline resolve"))
            #expect(f.task.port.requests == [pending])
        }
        #expect(f.workspace.pipeline.phase == .completed && f.workspace.pipeline.completedSteps == 3)
        #expect(f.workspace.pipeline.request == nil && f.task.session.pendingRequest == nil && f.task.session.commandDraft.isEmpty)
        let current = try f.task.store.readTask(item.occurrence.reference)
        #expect(current?.occurrence.facts.count == 1)
    }

    @Test func recoveredHistoricalReceiptDoesNotOverwriteAnActualLaterExecutionOrCleanDraft() async throws {
        let f = try CoreSearchFixture(durablePipeline: false); defer { f.close() }
        let item = try f.seedTask("prepare item")
        f.task.session.beginEditing(item)
        f.task.port.behavior = .loseReply
        try #require(f.command(command("prepare")))
        await f.workspace.pipeline.work?.value
        let pending = try #require(f.task.session.pendingRequest)
        let second = try TemporaryTaskStore(temporaryRoot: f.task.root, scope: .init(library: f.task.library))
        defer { try? second.close() }
        let storedCompletion = try second.readTask(item.occurrence.reference)
        let completed = try #require(storedCompletion)
        let reopen = try CoreTaskRequests.mutation(.reopen, fields: [:], item: completed, library: f.task.library)
        guard case .committed(let after) = try second.commit(.init(reference: f.task.request(), mutation: reopen)) else {
            Issue.record("Expected an independent reopen"); return
        }
        try #require(f.command("/pipeline resolve"))
        guard case .alreadyCommitted(let original)? = f.workspace.pipeline.write?.outcome else {
            Issue.record("Expected the original completed receipt"); return
        }
        #expect(original.request == pending.reference && original.output == completed)
        #expect(f.task.session.items.first == after.output && f.task.session.activeEditDraft?.baseline == after.output)
        #expect(after.output.occurrence.state == .pending && after.output.occurrence.facts.count == 2)
        #expect(f.task.port.requests == [pending])
    }

    private func command(_ query: String) -> String { #"/search query "\#(query)" | search tasks | task complete"# }

    private func fixedTask(library: LibraryID, title: String) throws -> TaskAggregateSnapshot {
        let id = try #require(UUID(uuidString: "FFFFFFFF-FFFF-4FFF-BFFF-FFFFFFFFFFFF"))
        let owner = ObjectRef(library: library, object: .init(rawValue: id))
        let definition = try TaskDefinition(reference: .init(object: owner, revision: .fresh()), title: title, kind: .oneTime)
        let occurrence = try TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh())
        let body = try ContentDocument(owner: .init(object: owner, kind: .taskDescription), revision: .fresh(), blocks: [])
        return try .init(definition: definition, occurrence: occurrence, document: body)
    }
}
