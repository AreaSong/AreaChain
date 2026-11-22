import ApplicationCore
import CoreContracts
import Domain
import LocalData
import XCTest

final class RecordDayQueryTests: XCTestCase {
    func testDateMatchesBeforeLimitAndSameTimePagesKeepObjectOrder() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let day = try CivilDate(year: 2026, month: 11, day: 14), other = try day.nextDay()
        for index in 0..<5 {
            try add(index, day: other, created: 20, to: store)
            try add(index + 5, day: day, created: 10, to: store)
        }
        let original = try store.listRecords(limit: 2)
        XCTAssertEqual(original.items.map(\.metadata.day), [other, other])
        XCTAssertEqual(try store.listRecords(limit: 2, after: original.next).items.map(\.metadata.day), [other, other])
        let expected = try store.listRecords(limit: 20).items.filter { $0.metadata.day == day }
        let first = try store.listRecords(on: day, limit: 2), second = try store.listRecords(on: day, limit: 2, after: first.next)
        let last = try store.listRecords(on: day, limit: 2, after: second.next)
        XCTAssertEqual(first.items + second.items + last.items, expected)
        XCTAssertEqual(first.next?.day, day)
        XCTAssertNil(last.next)
        XCTAssertEqual(try store.listRecords(on: other.nextDay(), limit: 2).items, [])
    }

    func testDateCursorRejectsWrongDayLibraryConnectionAndBothKindsOfWrite() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open()
        defer { try? first.close() }
        let day = try CivilDate(year: 2026, month: 11, day: 14), other = try day.nextDay()
        for index in 0..<3 { try add(index, day: day, created: 10, to: first) }
        let initial = try XCTUnwrap(first.listRecords(on: day, limit: 1).next)
        XCTAssertThrowsError(try first.listRecords(on: other, limit: 1, after: initial)) {
            XCTAssertEqual($0 as? RecordDayQueryError, .cursorMismatch)
        }
        let foreign = RecordDayListCursor(day: day, position: .init(createdAt: initial.position.createdAt,
            object: .init(library: .fresh(), object: initial.position.object.object)), stamp: initial.stamp)
        XCTAssertThrowsError(try first.listRecords(on: day, limit: 1, after: foreign)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary)
        }
        let second = try fixture.open()
        defer { try? second.close() }
        try assertStale(initial, in: second)
        try add(3, day: other, created: 5, to: second)
        try assertStale(initial, in: first)
        let afterExternalWrite = try XCTUnwrap(first.listRecords(on: day, limit: 1).next)
        try add(4, day: other, created: 6, to: first)
        try assertStale(afterExternalWrite, in: first)
        let beforeClose = try XCTUnwrap(first.listRecords(on: day, limit: 1).next)
        try first.close()
        let reopened = try fixture.open()
        defer { try? reopened.close() }
        try assertStale(beforeClose, in: reopened)
        XCTAssertEqual(try reopened.listRecords(on: day, limit: 5).items.count, 3)
    }

    private func assertStale(_ cursor: RecordDayListCursor, in store: TemporaryTaskStore) throws {
        XCTAssertThrowsError(try store.listRecords(on: cursor.day, limit: 1, after: cursor)) {
            XCTAssertEqual($0 as? RecordDayQueryError, .staleCursor)
        }
    }

    private func add(_ index: Int, day: CivilDate, created: Double, to store: TemporaryTaskStore) throws {
        let original = try RecordPersistenceExamples.snapshot(index, created: created)
        let metadata = RecordMetadata(reference: original.metadata.reference, title: nil, day: day,
            createdAt: original.metadata.createdAt, modifiedAt: original.metadata.modifiedAt)
        let snapshot = try RecordAggregateSnapshot(metadata: metadata, document: original.document)
        let saved = try store.commitRecord(RecordPersistenceExamples.operation(.create(snapshot)))
        XCTAssertEqual(try RecordPersistenceExamples.output(saved), snapshot)
    }
}
