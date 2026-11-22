import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class ContentSearchTests: XCTestCase {
    func testTwoHundredAndOneUnloadedObjectsAreFrozenAndPagedOncePerObject() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let tasks = try TaskTargetLookupExamples.seed(store, count: 201)
        let snapshot = try ContentSearchExamples.search(store, "Task")
        let hits = try ContentSearchExamples.items(snapshot)
        XCTAssertEqual(snapshot.status, .complete)
        XCTAssertEqual(snapshot.scannedObjects, 201)
        XCTAssertEqual(hits.count, 201)
        XCTAssertEqual(Set(hits.map(\.object.object)), Set(tasks.map { $0.definition.reference.object }))
        let last = try XCTUnwrap(hits.first { $0.object.object == tasks[200].definition.reference.object })
        XCTAssertEqual(last.object, tasks[200].definition.reference)
        XCTAssertEqual(last.documentVersion, tasks[200].document.version)
        let page = try snapshot.page(query: snapshot.query, limit: 100)
        let cursor = try XCTUnwrap(page.next)
        XCTAssertThrowsError(try snapshot.page(query: ContentSearchExamples.query("task"), after: cursor, limit: 100)) {
            XCTAssertEqual($0 as? ContentSearchError, .queryMismatch)
        }
        let another = try ContentSearchExamples.search(store, "Task")
        XCTAssertThrowsError(try another.page(query: another.query, after: cursor, limit: 100)) {
            XCTAssertEqual($0 as? ContentSearchError, .cursorMismatch)
        }
        XCTAssertThrowsError(try snapshot.page(query: snapshot.query, limit: 201))
    }

    func testTitleOnlyTaskNeedsNoDocumentAndSearchDoesNotCreateOne() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let task = try TaskAggregateExamples.snapshot(title: "needle title")
        try store.createTask(task.definition, occurrence: task.occurrence)
        let snapshot = try ContentSearchExamples.search(store)
        let hit = try XCTUnwrap(snapshot.hit(for: task.definition.reference.object))
        XCTAssertEqual(hit.object, task.definition.reference)
        XCTAssertNil(hit.documentVersion)
        XCTAssertEqual(hit.locations, [.title])
        XCTAssertNil(try store.openSearchHit(snapshot, object: hit.object.object, location: .title).location)
        XCTAssertNil(try store.readDocument(task.document.owner))
        XCTAssertEqual(try store.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM requests") }, 0)
    }

    func testOneHitCombinesOwnTitleBlocksAndStableTableCellsWithRealMetadataVersion() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let value = try ContentSearchExamples.record(store, blocks: [DocumentExamples.paragraph(0, "needle text"),
            ContentSearchExamples.table(), .init(id: DocumentExamples.block(2), content: .code(language: "swift", text: "needle code"))])
        let snapshot = try ContentSearchExamples.search(store)
        let hit = try XCTUnwrap(snapshot.hit(for: value.metadata.reference.object))
        XCTAssertEqual(snapshot.knownCount, 1)
        XCTAssertEqual(hit.object, value.metadata.reference)
        XCTAssertEqual(hit.documentVersion, value.document.version)
        XCTAssertEqual(hit.locations.count, 4)
        let cell = ContentSearchLocation.body(.init(owner: hit.object.object,
            position: .tableCell(block: DocumentExamples.block(1), row: DocumentExamples.row(0), column: DocumentExamples.column(0))))
        XCTAssertTrue(hit.locations.contains(cell))
        let opened = try XCTUnwrap(store.openSearchHit(snapshot, object: hit.object.object, location: cell).location)
        XCTAssertEqual(opened.object.document, value.document)
        XCTAssertEqual(opened.location.position, {
            if case .body(let position) = cell { return position.position }; return .object
        }())
        XCTAssertEqual(try ContentSearchExamples.search(store, "needle cell").knownCount, 1)
        XCTAssertEqual(try ContentSearchExamples.search(store, "swift").knownCount, 0)
        XCTAssertEqual(try ContentSearchExamples.search(store, value.document.revision.rawValue.uuidString).knownCount, 0)
    }

    func testMultipleExecutionsRemainOneObjectAndNeverChooseAnExecution() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let task = try ContentSearchExamples.task(store)
        let second = try TaskOccurrence(definition: task.definition, id: .fresh(), revision: .fresh())
        try store.queue.write { db in
            try db.execute(sql: "INSERT INTO occurrences(library,task,occurrence,revision,payload) VALUES (?,?,?,?,?)",
                arguments: [second.reference.task.library.rawValue.uuidString, second.reference.task.object.rawValue.uuidString,
                    second.reference.occurrence.rawValue.uuidString, second.revision.rawValue.uuidString, TaskSnapshotCoding.encode(second)])
            try OccurrenceRevisionHistory.reserve(second, in: db)
        }
        let result = try ContentSearchExamples.search(store)
        XCTAssertEqual(result.knownCount, 1)
        let opened = try store.openSearchHit(result, object: task.definition.reference.object, location: .title)
        XCTAssertEqual(opened.location?.object.document, task.document)
        XCTAssertThrowsError(try store.readTarget(.definition(task.definition.reference.object))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousDefinition)
        }
    }

    func testReferenceCycleDoesNotSearchTargetsOrMachineReferenceFields() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let firstObject = DomainExamples.numberedObject(20_000), secondObject = DomainExamples.numberedObject(20_001)
        let first = try ContentSearchExamples.record(store, index: 0, title: "source", blocks: [
            DocumentExamples.reference(0, occurrence: 0, target: .current(secondObject), owner: firstObject)])
        _ = try ContentSearchExamples.record(store, index: 1, title: "needle target", blocks: [
            DocumentExamples.reference(0, occurrence: 1, target: .current(firstObject), owner: secondObject)])
        let result = try ContentSearchExamples.search(store)
        XCTAssertEqual(result.knownCount, 1)
        XCTAssertNil(result.hit(for: first.metadata.reference.object))
        XCTAssertEqual(try ContentSearchExamples.search(store, secondObject.object.rawValue.uuidString).knownCount, 0)
    }
}
