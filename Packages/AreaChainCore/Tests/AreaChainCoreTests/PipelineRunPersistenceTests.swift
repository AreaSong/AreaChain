import ApplicationCore
import CoreContracts
import Domain
import LocalData
import XCTest

final class PipelineRunPersistenceTests: XCTestCase {
    func testDurableReadsPrepareAndAtomicCompletionAcrossConnections() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open()
        let item = try seed(first)
        let saved = try prepare(first)
        XCTAssertEqual(try first.listPipelineRuns(limit: 1, before: nil), [saved.summary])
        XCTAssertEqual(try first.listPipelineRuns(limit: 1, before: saved.ordinal), [])
        XCTAssertEqual(try first.readTask(item.occurrence.reference), item)
        let request = try XCTUnwrap(saved.prepared)
        guard case .state(let edit) = request.mutation else { return XCTFail("应保存原事项状态请求") }
        XCTAssertGreaterThan(edit.fact.recordedAt.value, saved.intent.submittedAt.value)
        try first.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readPipelineRun(saved.intent.id), saved)
        XCTAssertEqual(try reopened.readTask(item.occurrence.reference), item)
        let after = try confirmed(reopened.updatePipelineRun(saved.version, .commit))
        XCTAssertEqual(after.phase, .completed)
        XCTAssertEqual(after.search, saved.search)
        XCTAssertEqual(after.tasks, saved.tasks)
        XCTAssertEqual(after.prepared, request)
        let completed = try XCTUnwrap(reopened.readTask(item.occurrence.reference))
        XCTAssertEqual(completed.occurrence.state, .completed)
        XCTAssertEqual(completed.occurrence.facts.last?.time, edit.fact)
        XCTAssertEqual(try reopened.readBusinessHistory().events.map(\.kind), [.taskState, .task])
        XCTAssertEqual(try confirmed(reopened.updatePipelineRun(saved.version, .commit)), after)
        XCTAssertThrowsError(try reopened.updatePipelineRun(.init(id: saved.intent.id, revision: 1), .commit)) {
            XCTAssertEqual($0 as? PipelineRunError, .staleVersion)
        }
        XCTAssertEqual(try reopened.commit(request), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try reopened.resolve(request.reference), .rejected(.requestIdentityMismatch))
    }

    func testPreparedCompletionCannotWriteAcrossTaskRecycleAndRestore() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let item = try seed(first)
        let run = try prepare(first)
        let library = DomainExamples.scope.library
        let recycle = TaskLifecycleRequest(reference: .init(library: library, invocation: .fresh(), request: .fresh()),
            expected: item.definition.reference, revision: .fresh(), recycled: true, effectiveAt: try DomainExamples.instant(300))
        guard case .committed(let archived) = try second.commitTaskLifecycle(recycle) else { return XCTFail("Expected task archive") }
        let restore = TaskLifecycleRequest(reference: .init(library: library, invocation: .fresh(), request: .fresh()),
            expected: archived.output.definition.reference, revision: .fresh(), recycled: false, effectiveAt: try DomainExamples.instant(400))
        guard case .committed = try second.commitTaskLifecycle(restore) else { return XCTFail("Expected task restore") }
        let denied = try confirmed(first.updatePipelineRun(run.version, .commit))
        XCTAssertEqual(denied.phase, .rejected)
        XCTAssertEqual(denied.result, .rejected(.expectedStateMismatch))
        XCTAssertEqual(denied.prepared, run.prepared)
        XCTAssertEqual(try first.readTask(item.occurrence.reference)?.occurrence, item.occurrence)
    }

    func testCancelledPreparationRetainsReservationAndRejectsRemovedTail() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let item = try seed(first)
        let saved = try prepare(first)
        let request = try XCTUnwrap(saved.prepared)
        let stopped = try confirmed(second.updatePipelineRun(saved.version, .cancel))
        XCTAssertEqual(stopped.phase, .cancelled)
        XCTAssertThrowsError(try first.updatePipelineRun(saved.version, .commit))
        XCTAssertThrowsError(try first.updatePipelineRun(stopped.version, .resume))
        XCTAssertEqual(try first.commit(request), .rejected(.requestIdentityMismatch))
        let job = try OCRStoreExamples.seed(first, pages: 1)
        let read = try OCRExamples.result(job.definition, ordinal: 0)
        let recognized = try OCRStoreExamples.output(first.commitOCR(OCRStoreExamples.change(job, edit: .recordPage(ordinal: 0, result: read))))
        let bind = OCRStoreExamples.change(recognized, edit: .bindTarget(.task(request)))
        XCTAssertEqual(try first.commitOCR(bind), .rejected(.invalidInput))
        XCTAssertEqual(try first.commitOCR(OCRStoreExamples.change(recognized, edit: .resume, reference: request.reference)),
            .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try first.readOCRJob(job.definition.reference)?.bindings, [])
        XCTAssertEqual(try first.readTask(item.occurrence.reference), item)
        try fixture.sql("DELETE FROM pipeline_run_steps; DELETE FROM pipeline_runs")
        XCTAssertThrowsError(try first.readPipelineRun(saved.intent.id))
    }

    func testBodyChangesAndFailureToRecordTerminalCannotPublishCompletion() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let item = try seed(first)
        let saved = try prepare(first)
        try fixture.sql("""
            CREATE TRIGGER reject_terminal BEFORE UPDATE OF phase ON pipeline_runs
            WHEN NEW.phase='completed' BEGIN SELECT RAISE(ABORT,'fixture'); END
            """)
        XCTAssertThrowsError(try first.updatePipelineRun(saved.version, .commit))
        XCTAssertEqual(try first.readPipelineRun(saved.intent.id), saved)
        XCTAssertEqual(try first.readTask(item.occurrence.reference), item)
        XCTAssertEqual(try first.readBusinessHistory().events.map(\.kind), [.task])
        try fixture.sql("DROP TRIGGER reject_terminal")
        let block = try XCTUnwrap(item.document.blocks.first)
        _ = try second.applyDocument([.replaceText(block.id, "Changed")],
            context: .init(owner: item.document.owner, expectedRevision: item.document.revision, newRevision: .fresh()))
        let stopped = try confirmed(first.updatePipelineRun(saved.version, .commit))
        XCTAssertEqual(stopped.phase, .rejected)
        XCTAssertEqual(stopped.result, .rejected(.expectedStateMismatch))
        XCTAssertEqual(try first.readTask(item.occurrence.reference)?.occurrence, item.occurrence)
    }

    func testForgedQueryPartialResultsAndChangedIntentCannotAdvance() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        _ = try seed(store)
        let original = try intent()
        let first = try confirmed(store.beginPipelineRun(original))
        let different = try intent(id: original.id, text: "different")
        XCTAssertThrowsError(try store.beginPipelineRun(different))
        let forged = PipelineRunIntent(id: .fresh(), source: original.source, steps: original.steps,
            query: different.query, submittedAt: original.submittedAt)
        XCTAssertThrowsError(try store.beginPipelineRun(forged))
        let output = try store.search(original.query, cancellation: .init())
        let partial = ContentSearchSnapshot(query: output.query, hits: output.hits, status: .partial(.objectBudget),
                                           scannedObjects: output.scannedObjects)
        XCTAssertThrowsError(try store.updatePipelineRun(first.version, .search(partial)))
        XCTAssertThrowsError(try store.updatePipelineRun(first.version, .tasks([])))
        XCTAssertEqual(try store.readPipelineRun(original.id), first)
    }

    private func seed(_ store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let item = try TaskAggregateExamples.snapshot(11, title: "Pipeline target")
        return try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(item))))
    }

    private func intent(id: InvocationID = .fresh(), text: String = "Pipeline target") throws -> PipelineRunIntent {
        let source = "/search query \"\(text)\" | search tasks | task complete"
        guard case .command(let syntax) = try CommandParser.parse(source) else { throw PipelineRunError.unsupportedPlan }
        let bound = try CommandBinder.bind(syntax, registrations: PipelineCompletionContract.registrations)
        return try .init(id: id, source: source, steps: bound.steps,
            query: .init(query: .init(library: DomainExamples.scope.library, text: text, localeIdentifier: "en")),
            submittedAt: DomainExamples.instant(100))
    }

    private func prepare(_ store: TemporaryTaskStore) throws -> PipelineRunSnapshot {
        let plan = try intent()
        let run = try confirmed(store.beginPipelineRun(plan))
        let search = try store.search(plan.query, cancellation: .init())
        let read = try confirmed(store.updatePipelineRun(run.version, .search(search)))
        let tasks = try XCTUnwrap(search.completeHits(of: .task))
        let filtered = try confirmed(store.updatePipelineRun(read.version, .tasks(tasks)))
        return try confirmed(store.updatePipelineRun(filtered.version, .prepare))
    }

    private func confirmed(_ write: PipelineRunWrite) throws -> PipelineRunSnapshot {
        guard case .confirmed(let value) = write else { throw TaskPersistenceError.unavailable }
        return value
    }
}
