import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class TaskAggregateFailureTests: XCTestCase {
    func testCreationFailureAtBodyOrReceiptRollsBackEveryAggregatePart() throws {
        for table in ["documents", "requests"] {
            let fixture = try TaskStoreExamples()
            let store = try fixture.open()
            defer { try? store.close() }
            let initial = try TaskAggregateExamples.snapshot()
            let request = TaskAggregateExamples.request(.create(initial))
            try fixture.sql("CREATE TRIGGER fail_aggregate BEFORE INSERT ON \(table) BEGIN SELECT RAISE(ABORT,'synthetic'); END")
            XCTAssertThrowsError(try store.commit(request))
            XCTAssertNil(try store.readDefinition(initial.definition.reference.object))
            XCTAssertNil(try store.readOccurrence(initial.occurrence.reference))
            XCTAssertNil(try store.resolve(request.reference))
            XCTAssertEqual(try store.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM objects") }, 0)
            try fixture.sql("DROP TRIGGER fail_aggregate")
            XCTAssertEqual(try TaskAggregateExamples.output(store.commit(request)), initial)
        }
    }

    func testBodyOrReceiptFailureDuringCombinedEditKeepsTitleBodyAndRevisions() throws {
        for target in [("documents", "UPDATE"), ("requests", "INSERT")] {
            let fixture = try TaskStoreExamples()
            let store = try fixture.open()
            defer { try? store.close() }
            let initial = try TaskAggregateExamples.snapshot()
            _ = try store.commit(TaskAggregateExamples.request(.create(initial)))
            let request = TaskAggregateExamples.request(TaskAggregateExamples.edit(initial))
            try fixture.sql("CREATE TRIGGER fail_edit BEFORE \(target.1) ON \(target.0) BEGIN SELECT RAISE(ABORT,'synthetic'); END")
            XCTAssertThrowsError(try store.commit(request))
            XCTAssertEqual(try store.readTask(initial.occurrence.reference), initial)
            XCTAssertNil(try store.resolve(request.reference))
            try fixture.sql("DROP TRIGGER fail_edit")
            let saved = try TaskAggregateExamples.output(store.commit(request))
            XCTAssertEqual(saved.definition.title, "修改标题")
            XCTAssertEqual(try TaskAggregateExamples.body(saved), "修改正文")
        }
    }

    func testEitherDefinitionOrContentCASConflictRejectsWholeEdit() throws {
        for component in ["title", "body"] {
            let fixture = try TaskStoreExamples()
            let first = try fixture.open()
            let initial = try TaskAggregateExamples.snapshot()
            _ = try first.commit(TaskAggregateExamples.request(.create(initial)))
            let second = try fixture.open()
            defer { try? first.close(); try? second.close() }
            let stale = TaskAggregateExamples.request(TaskAggregateExamples.edit(initial))
            if component == "title" {
                let replacement = try TaskDefinition(reference: .init(object: initial.definition.reference.object, revision: .fresh()),
                    title: "另一窗口标题", kind: .oneTime)
                try second.updateDefinition(replacement, expectedRevision: initial.definition.reference.revision)
            } else {
                _ = try second.fixtureApplyDocument([.replaceText(DocumentExamples.block(0), "另一窗口正文")],
                    context: .init(owner: initial.document.owner, expectedRevision: initial.document.revision, newRevision: .fresh()))
            }
            let before = try first.readTask(initial.occurrence.reference)
            XCTAssertEqual(try first.commit(stale), .rejected(.expectedStateMismatch))
            XCTAssertEqual(try first.readTask(initial.occurrence.reference), before)
            XCTAssertNil(try first.resolve(stale.reference))
        }
    }

    func testInvalidLateDocumentEditAndInvalidStateNeverWritePartialTitleOrRequest() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let initial = try TaskAggregateExamples.snapshot()
        _ = try store.commit(TaskAggregateExamples.request(.create(initial)))
        let edit = TaskAggregateEdit(reference: initial.occurrence.reference, title: "不应保存", expectedDefinition: initial.definition.reference.revision,
            newDefinition: .fresh(), documentContext: .init(owner: initial.document.owner,
                expectedRevision: initial.document.revision, newRevision: .fresh()),
            documentEdits: [.replaceText(DocumentExamples.block(0), "不应保存"), .remove(DocumentExamples.block(999))])
        let invalid = TaskAggregateExamples.request(.edit(edit))
        XCTAssertEqual(try store.commit(invalid), .rejected(.invalidInput))
        XCTAssertNil(try store.resolve(invalid.reference))
        XCTAssertFalse(initial.occurrence.allowsSkipping)
        let state = TaskAggregateExamples.request(try TaskAggregateExamples.state(initial, command: .skip))
        XCTAssertEqual(try store.commit(state), .rejected(.invalidInput))
        XCTAssertNil(try store.resolve(state.reference))
        XCTAssertEqual(try store.readTask(initial.occurrence.reference), initial)
    }

    func testWrongScopeDuplicateCreationAndReadOfIncompleteAggregateAreExplicit() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let initial = try TaskAggregateExamples.snapshot()
        let wrong = CommitRequestRef(library: .fresh(), invocation: .fresh(), request: .fresh())
        XCTAssertEqual(try store.commit(TaskAggregateExamples.request(.create(initial), reference: wrong)), .rejected(.scopeMismatch))
        XCTAssertThrowsError(try store.resolve(wrong)) { XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary) }
        try store.createTask(initial.definition, occurrence: initial.occurrence)
        XCTAssertEqual(try store.commit(TaskAggregateExamples.request(.create(initial))), .rejected(.expectedStateMismatch))
        XCTAssertThrowsError(try store.readTask(initial.occurrence.reference)) { XCTAssertEqual($0 as? TaskAggregateError, .incompleteAggregate) }
        XCTAssertThrowsError(try store.listTasks(limit: 1)) { XCTAssertEqual($0 as? TaskAggregateError, .incompleteAggregate) }
    }

    func testResultTriggerCannotSubstituteAnotherCoherentRequestAndReceipt() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let initial = try TaskAggregateExamples.snapshot()
        let request = TaskAggregateExamples.request(.create(initial))
        try fixture.sql("""
            CREATE TRIGGER move_receipt AFTER INSERT ON requests BEGIN
                UPDATE requests SET request='00000000-0000-4000-8000-999999999999'; END
            """)
        XCTAssertThrowsError(try store.commit(request)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertNil(try store.readDefinition(initial.definition.reference.object))
        XCTAssertNil(try store.resolve(request.reference))
    }
}
