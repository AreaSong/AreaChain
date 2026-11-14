import CoreContracts
import ApplicationCore
import Domain
import XCTest

final class DocumentPersistenceTests: XCTestCase {
    func testAllBlocksLocalTableIDsAndReferenceSelectorsRoundTripOnBothEngines() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let store = try DocumentPersistenceExamples.open(engine, root: fixture.root)
            try store.tasks.createTask(DomainExamples.definition(), occurrence: DomainExamples.occurrence())
            for owner in [DocumentExamples.record, DocumentExamples.task] {
                try store.documents.fixtureCreateDocument(DocumentPersistenceExamples.rich(owner))
            }
            try store.close()
            let reopened = try DocumentPersistenceExamples.open(engine, root: fixture.root)
            defer { try? reopened.close() }
            for owner in [DocumentExamples.record, DocumentExamples.task] {
                let document = try XCTUnwrap(reopened.documents.readDocument(owner))
                XCTAssertEqual(document, try DocumentPersistenceExamples.rich(owner))
                XCTAssertEqual(document.blocks.count, 14)
                XCTAssertEqual(document.relations.map(\.source.position), [11, 12, 13].map { .block(DocumentExamples.block($0)) })
                XCTAssertEqual(document.relations.map(\.target), [.current(ContractExamples.resource),
                    .fixed(.init(object: ContractExamples.resource, contentRevision: ContractExamples.revision)), .current(ContractExamples.task)])
                let literal = try document.text(at: .init(owner: owner.object, position: .block(DocumentExamples.block(0))))
                XCTAssertEqual(Array(literal.utf8), Array("中文🙂\ne\u{301}\r\n\u{0}\t/task complete | > // =SUM(A1:A2)".utf8))
                XCTAssertNotEqual(document.blocks[6].content, document.blocks[7].content)
                for block in [9, 10] {
                    XCTAssertEqual(try document.text(at: .init(owner: owner.object, position: .tableCell(block: DocumentExamples.block(block),
                        row: DocumentExamples.row(0), column: DocumentExamples.column(0)))), "甲")
                }
            }
        }
    }

    func testOwnerKindsRequireExistingTaskAndCannotClaimSameObjectID() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let store = try DocumentPersistenceExamples.open(engine, root: fixture.root)
            defer { try? store.close() }
            let taskBody = try DocumentPersistenceExamples.rich(DocumentExamples.task)
            XCTAssertThrowsError(try store.documents.fixtureCreateDocument(taskBody)) {
                XCTAssertEqual($0 as? DocumentPersistenceError, .missingTask)
            }
            try store.tasks.createTask(DomainExamples.definition(), occurrence: DomainExamples.occurrence())
            XCTAssertNil(try store.documents.readDocument(DocumentExamples.task))
            let wrongRecord = DocumentOwner(object: ContractExamples.task, kind: .record)
            XCTAssertThrowsError(try store.documents.fixtureCreateDocument(DocumentPersistenceExamples.rich(wrongRecord))) {
                XCTAssertEqual($0 as? DocumentPersistenceError, .wrongOwnerKind)
            }
            try store.documents.fixtureCreateDocument(DocumentPersistenceExamples.rich(DocumentExamples.record))
            XCTAssertThrowsError(try store.tasks.createTask(DomainExamples.definition(object: ContractExamples.note),
                occurrence: DomainExamples.occurrence(object: ContractExamples.note))) {
                XCTAssertEqual($0 as? TaskPersistenceError, .duplicateIdentity)
            }
            XCTAssertThrowsError(try store.documents.readDocument(.init(object: ContractExamples.note, kind: .taskDescription))) {
                XCTAssertEqual($0 as? DocumentPersistenceError, .wrongOwnerKind)
            }
            try store.documents.fixtureCreateDocument(taskBody)
            XCTAssertEqual(try store.documents.readDocument(DocumentExamples.task), taskBody)
        }
    }

    func testDocumentCASNoChangeAndLateInvalidBatchKeepDurableValue() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let store = try DocumentPersistenceExamples.open(engine, root: fixture.root)
            let original = try DocumentPersistenceExamples.rich(DocumentExamples.record)
            try store.documents.fixtureCreateDocument(original)
            XCTAssertThrowsError(try store.documents.fixtureApplyDocument([.replaceText(DocumentExamples.block(0), "候选")],
                context: DocumentExamples.context(expected: ContractExamples.nextRevision))) { XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision) }
            XCTAssertThrowsError(try store.documents.fixtureApplyDocument([.replaceText(DocumentExamples.block(0), "候选"), .remove(DocumentExamples.block(99))],
                context: DocumentExamples.context())) { XCTAssertEqual($0 as? DocumentValidation, .missingBlock) }
            let exact = try original.text(at: .init(owner: original.owner.object, position: .block(DocumentExamples.block(0))))
            XCTAssertEqual(try store.documents.fixtureApplyDocument([.replaceText(DocumentExamples.block(0), exact)],
                context: DocumentExamples.context(new: original.revision)), .noChange(original))
            XCTAssertEqual(try store.documents.readDocument(original.owner), original)
            try store.close()
            let reopened = try DocumentPersistenceExamples.open(engine, root: fixture.root)
            defer { try? reopened.close() }
            XCTAssertEqual(try reopened.documents.readDocument(original.owner), original)
        }
    }

    func testRecordAndExistingTaskBodyPersistAndReopenWithoutReplayingEdits() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let store = try DocumentPersistenceExamples.open(engine, root: fixture.root)
            let task = try DomainExamples.occurrence()
            try store.tasks.createTask(DomainExamples.definition(), occurrence: task)
            for owner in [DocumentExamples.record, DocumentExamples.task] {
                let document = try ContentDocument(owner: owner, revision: ContractExamples.revision,
                    blocks: [DocumentExamples.paragraph(0, "中文🙂\ne\u{301}\r\n/task complete | > //")])
                try store.documents.fixtureCreateDocument(document)
                XCTAssertEqual(try store.documents.readDocument(owner), document)
                let result = try store.documents.fixtureApplyDocument([.replaceText(DocumentExamples.block(0), "保存后的正文\n第二行")],
                    context: DocumentExamples.context(owner: owner))
                XCTAssertEqual(result.document.revision, ContractExamples.nextRevision)
            }
            try store.close()
            let reopened = try DocumentPersistenceExamples.open(engine, root: fixture.root)
            defer { try? reopened.close() }
            for owner in [DocumentExamples.record, DocumentExamples.task] {
                let document = try XCTUnwrap(reopened.documents.readDocument(owner))
                XCTAssertEqual(document.revision, ContractExamples.nextRevision)
                XCTAssertEqual(try document.text(at: .init(owner: owner.object, position: .block(DocumentExamples.block(0)))), "保存后的正文\n第二行")
            }
            XCTAssertEqual(try reopened.tasks.readOccurrence(task.reference), task)
        }
    }
}
