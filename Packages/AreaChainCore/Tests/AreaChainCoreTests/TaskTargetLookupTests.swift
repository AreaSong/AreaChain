import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class TaskTargetLookupTests: XCTestCase {
    func testAuthoritativeOccurrenceDefinitionAndNameReachTheUnloaded201stTask() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let seeded = try TaskTargetLookupExamples.seed(store, count: 201)
        let page = try store.listTasks(limit: 100)
        let last = try XCTUnwrap(seeded.last)
        XCTAssertNotNil(page.next)
        XCTAssertFalse(page.items.contains(last))
        XCTAssertEqual(try store.readTarget(.occurrence(last.occurrence.reference)), last)
        XCTAssertEqual(try store.readTarget(.definition(last.definition.reference.object)), last)
        XCTAssertEqual(try store.readTarget(.name(last.definition.title)), last)
        let changed = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(
            TaskAggregateExamples.state(last, command: .complete))))
        XCTAssertEqual(changed.occurrence.state, .completed)
        XCTAssertEqual(try store.readTarget(.definition(last.definition.reference.object)), changed)
    }

    func testDuplicateNameBeyondTheFirstPageRejectsInsteadOfChoosingVisibleMatch() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let seeded = try TaskTargetLookupExamples.seed(store, count: 201)
        let first = try XCTUnwrap(seeded.first), last = try XCTUnwrap(seeded.last)
        let replacement = try TaskDefinition(reference: .init(object: last.definition.reference.object, revision: .fresh()),
                                             title: first.definition.title, kind: .oneTime)
        try store.updateDefinition(replacement, expectedRevision: last.definition.reference.revision)
        XCTAssertEqual(try store.listTasks(limit: 100).items.filter { $0.definition.title == first.definition.title }.count, 1)
        XCTAssertThrowsError(try store.readTarget(.name(first.definition.title))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousName)
        }
        XCTAssertEqual(try store.readTarget(.occurrence(last.occurrence.reference)).definition, replacement)
        XCTAssertEqual(try store.readTarget(.definition(first.definition.reference.object)), first)
    }

    func testMultipleExecutionsRejectDefinitionAndNameButKeepExplicitExecutionReachable() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try XCTUnwrap(TaskTargetLookupExamples.seed(store, count: 1).first)
        let other = try TaskOccurrence(definition: original.definition, id: .fresh(), revision: .fresh())
        let external = try DatabaseQueue(path: fixture.url.path)
        defer { try? external.close() }
        try external.write { db in
            let reference = other.reference
            try db.execute(sql: "INSERT INTO occurrences(library,task,occurrence,revision,payload) VALUES (?,?,?,?,?)",
                arguments: [reference.task.library.rawValue.uuidString, reference.task.object.rawValue.uuidString,
                            reference.occurrence.rawValue.uuidString, other.revision.rawValue.uuidString, TaskSnapshotCoding.encode(other)])
            try OccurrenceRevisionHistory.reserve(other, in: db)
        }
        for query in [TaskTargetLookup.definition(original.definition.reference.object), .name(original.definition.title)] {
            XCTAssertThrowsError(try store.readTarget(query)) { XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousDefinition) }
        }
        XCTAssertEqual(try store.readTarget(.occurrence(original.occurrence.reference)), original)
        XCTAssertEqual(try store.readTarget(.occurrence(other.reference)).occurrence, other)
    }

    func testDefinitionWithNoExecutionDoesNotInventAnExecution() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try TaskAggregateExamples.snapshot()
        try store.queue.write { db in
            // 仅使用底层合法的定义和正文入口，没有发行过执行。
            try store.insertTaskDefinition(original.definition, in: db)
            try store.insertTaskDocument(original.document, in: db)
            try store.validateAggregateRead(db)
        }
        XCTAssertEqual(try store.readTaskDefinitionContent(.definition(original.definition.reference.object)), TaskDefinitionContent(original))
        for query in [TaskTargetLookup.definition(original.definition.reference.object), .name(original.definition.title)] {
            XCTAssertThrowsError(try store.readTarget(query)) { XCTAssertEqual($0 as? TaskTargetLookupError, .missingTarget) }
        }
        XCTAssertEqual(try store.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM occurrences") }, 0)
    }

    func testDeletingAnIssuedPrimitiveExecutionCannotMasqueradeAsANeverIssuedExecution() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        defer { try? store.close() }
        let item = try XCTUnwrap(TaskTargetLookupExamples.seed(store, count: 1).first)
        try fixture.sql("DELETE FROM occurrence_revisions; DELETE FROM occurrences")
        XCTAssertThrowsError(try store.readTarget(.definition(item.definition.reference.object))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testCanonicalUnicodeNameEqualityAndCaseSensitivityMatchSharedResolver() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let snapshots = try [TaskAggregateExamples.snapshot(0, title: "é"), TaskAggregateExamples.snapshot(1, title: "e\u{301}"),
                             TaskAggregateExamples.snapshot(2, title: "A"), TaskAggregateExamples.snapshot(3, title: "a")]
        for value in snapshots { try store.createTask(value.definition, occurrence: value.occurrence); try store.fixtureCreateDocument(value.document) }
        for name in ["é", "e\u{301}"] {
            XCTAssertThrowsError(try store.readTarget(.name(name))) { XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousName) }
        }
        XCTAssertEqual(try store.readTarget(.name("A")), snapshots[2])
        XCTAssertEqual(try store.readTarget(.name("a")), snapshots[3])
    }

    func testSharedClassifierKeepsQuotedLiteralsContextAndExplicitReferencesSeparate() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let actual = try XCTUnwrap(TaskTargetLookupExamples.seed(store, count: 1).first)
        let occurrence = CommandExamples.reference(actual.occurrence), object = CommandExamples.object(actual.definition)
        let names = ["@current", "@selected", "occ:bad", occurrence, object]
        let literals = try names.enumerated().map { try TaskAggregateExamples.snapshot($0.offset + 10, title: $0.element) }
        for literal in literals { try store.createTask(literal.definition, occurrence: literal.occurrence); try store.fixtureCreateDocument(literal.document) }
        XCTAssertEqual(try CommandTargetResolver.classify(TaskTargetLookupExamples.word("@current"), in: DomainExamples.scope), .current)
        XCTAssertEqual(try CommandTargetResolver.classify(TaskTargetLookupExamples.word("@selected"), in: DomainExamples.scope), .selected)
        for (index, name) in names.enumerated() {
            XCTAssertEqual(try TaskTargetLookupExamples.read("'\(name)'", from: store), literals[index])
        }
        XCTAssertThrowsError(try TaskTargetLookupExamples.read("occ:bad", from: store)) {
            XCTAssertEqual($0 as? CommandIssue, .invalidReference("occ:bad"))
        }
        XCTAssertEqual(try TaskTargetLookupExamples.read(occurrence, from: store), actual)
        XCTAssertEqual(try TaskTargetLookupExamples.read(object, from: store), actual)
    }

    func testWrongLibraryAndMissingReferencesNeverFallBackToSameTitle() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let foreign = OccurrenceRef(task: .init(library: .fresh(), object: .fresh()), occurrence: .fresh())
        let text = "occ:\(foreign.task.library.rawValue.uuidString)/\(foreign.task.object.rawValue.uuidString)/\(foreign.occurrence.rawValue.uuidString)"
        let literal = try TaskAggregateExamples.snapshot(title: text)
        try store.createTask(literal.definition, occurrence: literal.occurrence); try store.fixtureCreateDocument(literal.document)
        XCTAssertThrowsError(try TaskTargetLookupExamples.read(text, from: store)) {
            XCTAssertEqual($0 as? ContractViolation, .libraryMismatch(expected: DomainExamples.scope.library, actual: foreign.task.library))
        }
        for query in [TaskTargetLookup.occurrence(foreign), .definition(foreign.task)] {
            XCTAssertThrowsError(try store.readTarget(query)) { XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary) }
        }
        let missing = OccurrenceRef(task: DomainExamples.numberedObject(999), occurrence: .fresh())
        for query in [TaskTargetLookup.occurrence(missing), .definition(missing.task), .name("not present")] {
            XCTAssertThrowsError(try store.readTarget(query)) { XCTAssertEqual($0 as? TaskTargetLookupError, .missingTarget) }
        }
        XCTAssertEqual(try TaskTargetLookupExamples.read("'\(text)'", from: store), literal)
    }

    func testCorruptNonmatchingDefinitionCannotBeSkippedToProveUniqueName() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let values = try TaskTargetLookupExamples.seed(store, count: 2)
        try fixture.sql("UPDATE tasks SET payload=x'0001' WHERE object='\(values[1].definition.reference.object.object.rawValue.uuidString)'")
        XCTAssertThrowsError(try store.readTarget(.name(values[0].definition.title))) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
        XCTAssertThrowsError(try store.readTarget(.occurrence(values[0].occurrence.reference))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testMissingDescriptionIsNotACompleteTargetAndReadsDoNotSealWriteQualification() throws {
        let fixture = try TaskStoreExamples()
        let store = try fixture.open()
        defer { try? store.close() }
        let original = try TaskAggregateExamples.snapshot()
        try store.createTask(original.definition, occurrence: original.occurrence)
        for query in [TaskTargetLookup.occurrence(original.occurrence.reference), .definition(original.definition.reference.object),
                      .name(original.definition.title)] {
            XCTAssertThrowsError(try store.readTarget(query)) { XCTAssertEqual($0 as? TaskAggregateError, .incompleteAggregate) }
        }
        try store.fixtureCreateDocument(original.document)
        let before = store.auditSnapshot
        XCTAssertEqual(try store.readTarget(.name(original.definition.title)), original)
        XCTAssertEqual(store.auditSnapshot, before)
    }
}
