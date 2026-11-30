import ApplicationCore
import CoreContracts
import Domain
import LocalData
import TaskStoreCoding
import XCTest

final class FilteredPipelineTests: XCTestCase {
    func testFrozenIntersectionSurvivesRenamingAndNewMatchingObjectsAcrossAReopen() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open()
        let other = try fixture.open(); defer { try? other.close() }
        let task = try seed(10, in: first), decoy = try seed(11, in: first)
        let a = try tag(30, "Primary", in: first), b = try tag(31, "Second", in: first)
        _ = try attach(a, to: task, in: first)
        _ = try attach(b, to: task, in: first)
        _ = try attach(a, to: decoy, in: first)
        let intent = try plan("Needle --types task --tags Primary,Second", text: "Needle", tags: [a, b])
        let run = try done(first.beginPipelineRun(intent))
        let newA = try saveTag(.rename(.init(expected: a.reference, newRevision: .fresh(), name: "Renamed")), in: other).tag
        let replacement = try tag(32, "Primary", in: other)
        _ = try attach(replacement, to: decoy, in: other)
        let beforeQuery = try lifecycle(b, recycle: true, at: 200, in: other)
        let activeB = try lifecycle(beforeQuery, recycle: false, at: 210, in: other)
        XCTAssertEqual(try done(first.beginPipelineRun(intent)), run)
        let searched = try sealResults(run, in: first)
        XCTAssertEqual(searched.tasks?.map(\.object), [task.definition.reference])
        XCTAssertEqual(Set(searched.search?.pipelineWitness?.tags.map(\.tag) ?? []), intent.query.query.directTags)
        let bindings = searched.search?.pipelineWitness?.tags
        XCTAssertEqual(bindings?.first(where: { $0.tag == b.reference.object })?.lifecycleRevision, activeB.reference.revision)
        XCTAssertNil(bindings?.first(where: { $0.tag == a.reference.object })?.lifecycleRevision)
        _ = try attach(activeB, to: decoy, in: other)
        _ = try saveTag(.rename(.init(expected: newA.reference, newRevision: .fresh(), name: "Renamed again")), in: other)
        let prepared = try done(first.updatePipelineRun(searched.version, .prepare))
        let request = try XCTUnwrap(prepared.prepared)
        guard case .state(let edit) = request.mutation else { return XCTFail("Expected prepared completion") }
        try first.close()

        let reopened = try fixture.open(); defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readPipelineRun(intent.id), prepared)
        let result = try XCTUnwrap(try reopened.readPipelineRun(intent.id)?.search)
        let originalSearchVersion = try XCTUnwrap(result.pipelineWitness?.version)
        XCTAssertNil(result.pipelineWitness?.connection)
        XCTAssertEqual(try done(reopened.updatePipelineRun(originalSearchVersion, .search(result))), prepared)
        let changedResult = ContentSearchSnapshot(query: result.query, hits: result.hits, status: .complete,
            scannedObjects: result.scannedObjects, pipelineWitness: result.pipelineWitness)
        XCTAssertThrowsError(try reopened.updatePipelineRun(originalSearchVersion, .search(changedResult))) {
            XCTAssertEqual($0 as? PipelineRunError, .invalidOutput)
        }
        let completed = try done(reopened.updatePipelineRun(prepared.version, .commit))
        XCTAssertEqual(completed.phase, .completed)
        XCTAssertEqual(completed.prepared, request)
        XCTAssertEqual(try reopened.readTask(task.occurrence.reference)?.occurrence.facts.last?.time, edit.fact)
        XCTAssertEqual(try reopened.readTask(decoy.occurrence.reference)?.occurrence, decoy.occurrence)
        _ = try lifecycle(activeB, recycle: true, at: 300, in: other)
        XCTAssertEqual(try done(reopened.updatePipelineRun(prepared.version, .commit)), completed)
        XCTAssertEqual(try reopened.readPipelineRun(intent.id), completed)
        XCTAssertEqual(try reopened.readTask(task.occurrence.reference)?.occurrence.facts.count, 1)
    }

    func testFreshNameMappingAndExplicitIdentityAreCheckedWithoutCreatingAnIntent() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? store.close(); try? other.close() }
        let a = try tag(30, "Original", in: store)
        let old = try plan("--types task --tags Original", tags: [a])
        _ = try saveTag(.rename(.init(expected: a.reference, newRevision: .fresh(), name: "Changed")), in: other)
        let replacement = try tag(31, "Original", in: other)
        XCTAssertThrowsError(try store.beginPipelineRun(old)) { XCTAssertEqual($0 as? PipelineRunError, .unavailableTag) }
        XCTAssertNil(try store.readPipelineRun(old.id))
        let wrongID = try plan("--types task --tags tag:" + replacement.reference.object.object.rawValue.uuidString, tags: [a])
        XCTAssertThrowsError(try store.beginPipelineRun(wrongID)) { XCTAssertEqual($0 as? PipelineRunError, .unsupportedPlan) }
        let wrongType = try plan("--types record --tags Original", tags: [replacement])
        XCTAssertThrowsError(try store.beginPipelineRun(wrongType)) { XCTAssertEqual($0 as? PipelineRunError, .unsupportedPlan) }
        XCTAssertEqual(try store.listPipelineRuns(limit: 10, before: nil), [])
    }

    func testUnavailableAndReplacedEdgesOrTagLifecycleRejectAtEitherWriteStage() throws {
        for beforePrepare in [false, true] {
            for change in Change.allCases { try reject(beforePrepare: beforePrepare, change: change) }
        }
    }

    private enum Change: CaseIterable { case unlink, edgeABA, recycle, tagABA }
    private func reject(beforePrepare: Bool, change: Change) throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(), other = try fixture.open()
        defer { try? store.close(); try? other.close() }
        let task = try seed(12, in: store), tag = try tag(30, "Choice", in: store)
        let edge = try attach(tag, to: task, in: store)
        let intent = try plan("--types task --tags Choice", tags: [tag])
        let sealed = try sealResults(done(store.beginPipelineRun(intent)), in: store)
        XCTAssertEqual(sealed.tasks?.first?.locations, [.object])
        let before = try beforePrepare ? sealed : done(store.updatePipelineRun(sealed.version, .prepare))
        switch change {
        case .unlink, .edgeABA:
            let removed = try attach(tag, to: task, previous: edge, linked: false, in: other)
            if change == .edgeABA { _ = try attach(tag, to: task, previous: removed, in: other) }
        case .recycle, .tagABA:
            let recycled = try lifecycle(tag, recycle: true, at: 300, in: other)
            if change == .tagABA { _ = try lifecycle(recycled, recycle: false, at: 400, in: other) }
        }
        let denied = try done(store.updatePipelineRun(before.version, beforePrepare ? .prepare : .commit))
        XCTAssertEqual(denied.phase, .rejected, "\(beforePrepare) \(change)")
        XCTAssertEqual(denied.result, .rejected(.expectedStateMismatch))
        XCTAssertEqual(denied.search, sealed.search)
        XCTAssertEqual(denied.tasks, sealed.tasks)
        XCTAssertEqual(denied.prepared, before.prepared)
        XCTAssertEqual(try store.readTask(task.occurrence.reference), task)
        XCTAssertEqual(try store.readPipelineRun(intent.id), denied)
        XCTAssertThrowsError(try store.updatePipelineRun(denied.version, .resume))
        XCTAssertEqual(try store.readBusinessHistory().events.filter { $0.kind == .taskState }, [])
    }

    func testPartialAndBorrowedProofOrSmartOriginDoNotSeal() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let task = try seed(10, in: store)
        _ = try seed(11, in: store)
        let narrow = try plan("--types task", budget: .init(maxObjects: 1))
        let run = try done(store.beginPipelineRun(narrow))
        let partial = try store.readPipelineSearch(run.version, cancellation: .init())
        XCTAssertEqual(partial.status, .partial(.objectBudget))
        XCTAssertThrowsError(try store.updatePipelineRun(run.version, .search(partial)))
        XCTAssertEqual(try store.readPipelineRun(narrow.id), run)
        let intent = try plan("--types task")
        let a = try done(store.beginPipelineRun(intent))
        let b = try done(store.beginPipelineRun(plan("--types task")))
        let found = try store.readPipelineSearch(a.version, cancellation: .init())
        XCTAssertThrowsError(try store.updatePipelineRun(b.version, .search(found)))
        let ordinary = ContentSearchQuery(library: narrow.query.query.library, text: "Needle")
        let originOnly = ContentSearchSnapshot(query: ordinary, hits: [], status: .complete, scannedObjects: 0,
            collectionOrigin: task.definition.reference)
        XCTAssertThrowsError(try PipelineRunCoding.encode(originOnly, current: true))
        let ui = try store.search(intent.query, cancellation: .init())
        XCTAssertThrowsError(try store.updatePipelineRun(a.version, .search(ui)))
        XCTAssertEqual(try store.readPipelineRun(intent.id), a)
    }

    func testSameLibraryAndSameRunCannotLoanAOneMatchReadToAnIndependentDatabase() throws {
        let aFixture = try TaskStoreExamples(), bFixture = try TaskStoreExamples()
        let a = try aFixture.open(), b = try bFixture.open()
        defer { try? a.close(); try? b.close() }
        let target = try seed(10, in: a)
        XCTAssertEqual(try seed(10, in: b), target)
        _ = try seed(11, in: b)
        let intent = try plan("--types task")
        let first = try done(a.beginPipelineRun(intent)), second = try done(b.beginPipelineRun(intent))
        XCTAssertEqual(first.version, second.version)
        let read = try a.readPipelineSearch(first.version, cancellation: .init())
        XCTAssertEqual(read.knownCount, 1)
        XCTAssertThrowsError(try b.updatePipelineRun(second.version, .search(read))) {
            XCTAssertEqual($0 as? PipelineRunError, .invalidOutput)
        }
        XCTAssertEqual(try b.readPipelineRun(intent.id), second)
        let bRead = try b.readPipelineSearch(second.version, cancellation: .init())
        XCTAssertEqual(bRead.knownCount, 2)
        XCTAssertEqual(try done(b.updatePipelineRun(second.version, .search(bRead))).search?.knownCount, 2)
    }

    private func seed(_ number: Int, in store: TemporaryTaskStore) throws -> TaskAggregateSnapshot {
        let task = try TaskAggregateExamples.snapshot(number, title: "Needle \(number)")
        return try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(.create(task))))
    }
    private func plan(_ arguments: String, text: String = "", tags: [LibraryTag] = [], types: Set<ContentSearchObjectKind> = [.task],
                      budget: ContentSearchBudget = .init()) throws -> PipelineRunIntent {
        let source = "/search query \(arguments) | search tasks | task complete"
        guard case .command(let syntax) = try CommandParser.parse(source) else { throw PipelineRunError.unsupportedPlan }
        let steps = try CommandBinder.bind(syntax, registrations: PipelineCompletionContract.registrations).steps
        let bindings = tags.map(\.reference.object)
        let query = ContentSearchQuery(library: DomainExamples.scope.library, text: text, localeIdentifier: "en_US",
            types: types, directTags: Set(bindings))
        return try .init(id: .fresh(), source: source, steps: steps, query: .init(query: query, budget: budget),
            submittedAt: DomainExamples.instant(100), tagBindings: bindings)
    }
    private func sealResults(_ run: PipelineRunSnapshot, in store: TemporaryTaskStore) throws -> PipelineRunSnapshot {
        let found = try store.readPipelineSearch(run.version, cancellation: .init())
        let saved = try done(store.updatePipelineRun(run.version, .search(found)))
        return try done(store.updatePipelineRun(saved.version, .tasks(XCTUnwrap(found.completeHits(of: .task)))))
    }
    private func done(_ value: PipelineRunWrite) throws -> PipelineRunSnapshot {
        guard case .confirmed(let snapshot) = value else { throw TaskPersistenceError.unavailable }
        return snapshot
    }
    private func tag(_ number: Int, _ name: String, in store: TemporaryTaskStore) throws -> LibraryTag {
        let value = try LibraryTag(reference: .init(object: DomainExamples.numberedObject(number), revision: .fresh()), name: name)
        return try saveTag(.create(value), in: store).tag
    }
    private func attach(_ tag: LibraryTag, to task: TaskAggregateSnapshot, previous: TagMembership? = nil, linked: Bool = true,
                        in store: TemporaryTaskStore) throws -> TagMembership {
        let edge = TagMembership(tag: tag.reference.object, member: .init(object: task.definition.reference.object, kind: .task),
            id: previous?.id ?? .fresh(), revision: .fresh(), isLinked: linked)
        let edit = TagMembershipEdit(tag: tag.reference, expectedRevision: previous?.revision, proposed: edge)
        return try XCTUnwrap(saveTag(.membership(edit), in: store).membership)
    }
    private func lifecycle(_ tag: LibraryTag, recycle: Bool, at time: Double, in store: TemporaryTaskStore) throws -> LibraryTag {
        try saveTag(.lifecycle(.init(expected: tag.reference, newRevision: .fresh(), isRecycled: recycle,
            effectiveAt: DomainExamples.instant(time))), in: store).tag
    }
    private func saveTag(_ mutation: TagMutation, in store: TemporaryTaskStore) throws -> TagStoredValue {
        let reference = CommitRequestRef(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh())
        guard case .committed(let receipt) = try store.commitTag(.init(reference: reference, mutation: mutation)) else {
            throw TaskPersistenceError.corruptRecord
        }
        return receipt.output
    }
}
