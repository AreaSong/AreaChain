import ApplicationCore
import CoreContracts
import Domain
import XCTest

final class DocumentObjectTests: XCTestCase {
    func testTaskRecordMutualReferencesKeepStableObjectsAndCurrentBacklinksExcludeHistory() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let task = try TaskAggregateExamples.snapshot()
        let record = try RecordPersistenceExamples.snapshot()
        _ = try store.commit(TaskAggregateExamples.request(.create(task)))
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(record)))
        let sourceBlock = BodyBlockID.fresh(), relationID = RelationID.fresh()
        let relation = try RelationRef(id: relationID, source: .init(owner: record.metadata.reference.object, position: .block(sourceBlock)),
                                      target: .current(task.definition.reference.object))
        let block = try ContentBlock(id: sourceBlock, content: .reference(kind: .object, relation: relation))
        let edits: [DocumentEdit] = [.insert(block, before: nil), .move(sourceBlock, before: DocumentExamples.block(0))]
        let recordEdit = try RecordPersistenceExamples.edit(record, edits: edits)
        let linked = try RecordPersistenceExamples.output(store.commitRecord(RecordPersistenceExamples.operation(.edit(recordEdit))))
        let taskBlock = BodyBlockID.fresh()
        let inverse = try RelationRef(id: .fresh(), source: .init(owner: task.definition.reference.object, position: .block(taskBlock)),
                                     target: .current(record.metadata.reference.object))
        let taskEdit = TaskAggregateEdit(reference: task.occurrence.reference, title: task.definition.title,
            expectedDefinition: task.definition.reference.revision, newDefinition: .fresh(),
            documentContext: .init(owner: task.document.owner, expectedRevision: task.document.revision, newRevision: .fresh()),
            documentEdits: [.insert(try .init(id: taskBlock, content: .reference(kind: .object, relation: inverse)), before: nil)])
        _ = try store.commit(TaskAggregateExamples.request(.edit(taskEdit)))
        XCTAssertEqual(try store.readBacklinks(to: task.definition.reference.object), [relation])
        XCTAssertEqual(try store.readBacklinks(to: record.metadata.reference.object), [inverse])
        let replacement = try RecordPersistenceExamples.snapshot(1)
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(replacement)))
        let change = try RecordPersistenceExamples.edit(linked,
            edits: [.replaceReference(sourceBlock, target: .current(replacement.metadata.reference.object))])
        let updated = try RecordPersistenceExamples.output(store.commitRecord(RecordPersistenceExamples.operation(.edit(change))))
        let savedRelation = try XCTUnwrap(updated.document.relations.first)
        XCTAssertEqual(savedRelation.id, relationID); XCTAssertEqual(savedRelation.source, relation.source)
        XCTAssertEqual(updated.document.blocks.first?.id, sourceBlock)
        XCTAssertEqual(try store.readBacklinks(to: task.definition.reference.object), [])
        XCTAssertEqual(try store.readBacklinks(to: replacement.metadata.reference.object), [savedRelation])
        let originalTask = try XCTUnwrap(store.readObjectDocument(task.definition.reference.object))
        XCTAssertEqual(originalTask.document.owner.object, task.definition.reference.object)
        XCTAssertEqual(try store.readLocation(.current(savedRelation.source.owner), position: savedRelation.source.position).location, savedRelation.source)
    }

    func testFixedVersionsAndRemovedLocationsNeverFallBackToCurrentOrNeighbor() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let value = try RecordPersistenceExamples.snapshot()
        let table = try ContentBlock(id: DocumentExamples.block(1), content: .table(DocumentExamples.table()))
        let document = try ContentDocument(owner: value.document.owner, revision: value.document.revision, blocks: value.document.blocks + [table])
        let original = try RecordAggregateSnapshot(metadata: value.metadata, document: document)
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(original)))
        let fixed = ContentReference.fixed(original.document.version)
        let position = BodyLocation.Position.tableCell(block: table.id, row: DocumentExamples.row(0), column: DocumentExamples.column(0))
        XCTAssertEqual(try store.readLocation(fixed, position: position).object.document, original.document)
        let changed = try RecordPersistenceExamples.output(store.commitRecord(RecordPersistenceExamples.operation(.edit(
            RecordPersistenceExamples.edit(original, edits: [.remove(table.id)])))))
        XCTAssertEqual(try store.readLocation(fixed, position: position).object.document, original.document)
        let unknown = ContentReference.fixed(.init(object: fixed.object, contentRevision: .fresh()))
        XCTAssertThrowsError(try store.readLocation(unknown, position: .object)) {
            XCTAssertEqual($0 as? DocumentObjectReadError, .versionUnavailable)
        }
        XCTAssertThrowsError(try store.readLocation(.current(changed.metadata.reference.object), position: position)) {
            XCTAssertEqual($0 as? DocumentObjectReadError, .missingLocation)
        }
        XCTAssertEqual(try store.readLocation(.current(changed.metadata.reference.object), position: .object).object.document, changed.document)
    }

    func testReferenceReplacementNoChangeAndWrongLibraryAreAtomic() throws {
        let owner = DocumentExamples.record
        let block = try DocumentExamples.reference(0, occurrence: 0, owner: owner.object)
        let original = try ContentDocument(owner: owner, revision: ContractExamples.revision, blocks: [block])
        let target = try XCTUnwrap(original.relations.first).target
        XCTAssertEqual(try original.applying([.replaceReference(block.id, target: target)], context: DocumentExamples.context()), .noChange(original))
        let foreign = ObjectRef(library: ContractExamples.otherLibrary, object: .fresh())
        XCTAssertThrowsError(try original.applying([.replaceReference(block.id, target: .current(foreign))], context: DocumentExamples.context())) {
            XCTAssertEqual($0 as? ContractViolation, .libraryMismatch(expected: owner.object.library, actual: foreign.library))
        }
        XCTAssertEqual(original.blocks, [block])
    }
}
