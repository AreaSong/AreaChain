import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class DocumentBusinessHistoryTests: XCTestCase {
    func testInterleavedEditsAndExecutionRestoreIssuedVersionsAcrossReopen() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open()
        let resource = try seedResource(first)
        let record = try seedTableRecord(first, resource: .fixed(resource))
        let task = try TaskAggregateExamples.snapshot(100, title: "Original task")
        _ = try first.commit(TaskAggregateExamples.request(.create(task)))
        let done = try TaskAggregateExamples.output(first.commit(TaskAggregateExamples.request(TaskAggregateExamples.state(task, command: .complete))))
        let taskEdit = TaskAggregateExamples.request(TaskAggregateExamples.edit(done, title: "Changed task", body: "Changed body"))
        let edited = try TaskAggregateExamples.output(first.commit(taskEdit))
        let block = record.document.blocks[0], reference = record.document.blocks[1]
        guard case .table(let table) = block.content else { return XCTFail("Expected table") }
        let edits: [DocumentEdit] = [.remove(reference.id), .table(block.id, .removeRow(table.rows[0].id)),
            .table(block.id, .removeColumn(table.columns[1]))]
        let changed = try editRecord(record, title: "Edited", day: CivilDate(year: 2026, month: 11, day: 20), edits: edits, in: first)
        XCTAssertTrue(try first.readBacklinks(to: resource.object).isEmpty)
        try first.close()
        try FileManager.default.removeItem(at: fixture.url.appendingPathExtension("resources"))
        let store = try fixture.open(); defer { try? store.close() }
        let undoRecord = try command(.undo, store)
        let prior = try recordOutput(apply(undoRecord, in: store))
        XCTAssertNil(prior.metadata.title)
        XCTAssertEqual(prior.metadata.day, record.metadata.day)
        XCTAssertEqual(prior.metadata.createdAt, record.metadata.createdAt)
        XCTAssertEqual(prior.metadata.modifiedAt, undoRecord.time)
        XCTAssertEqual(prior.document.blocks, record.document.blocks)
        XCTAssertNotEqual(prior.document.revision, record.document.revision)
        XCTAssertEqual(try store.readBacklinks(to: resource.object), record.document.relations)
        XCTAssertThrowsError(try store.openResource(.fixed(resource))) { XCTAssertEqual($0 as? ResourceValidation, .missingBytes) }
        try verifyTaskCycle(store, task: task, done: done, edited: edited)
        let redone = try recordOutput(apply(command(.redo, store), in: store))
        XCTAssertEqual(redone.metadata.title, changed.metadata.title)
        XCTAssertEqual(redone.metadata.day, changed.metadata.day)
        XCTAssertEqual(redone.document.blocks, changed.document.blocks)
        XCTAssertTrue(try store.readBacklinks(to: resource.object).isEmpty)
        XCTAssertEqual(try store.commitBusinessHistory(undoRecord), try store.resolveBusinessHistory(undoRecord.reference))
        XCTAssertEqual(try store.resolveRecord(undoRecord.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.readLocation(.fixed(record.document.version), position: .object).object.document, record.document)
        XCTAssertEqual(try store.readLocation(.fixed(prior.document.version), position: .object).object.document, prior.document)
        XCTAssertEqual(try store.readLocation(.current(record.metadata.reference.object), position: .object).object.document, redone.document)
    }

    func testEarlierDescriptionUndoPreservesExecutionFactsAppendedByUndoingCompletion() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let original = try TaskAggregateExamples.snapshot(42, title: "Original")
        _ = try store.commit(TaskAggregateExamples.request(.create(original)))
        let edited = try TaskAggregateExamples.output(store.commit(TaskAggregateExamples.request(TaskAggregateExamples.edit(original))))
        _ = try store.commit(TaskAggregateExamples.request(TaskAggregateExamples.state(edited, command: .complete)))
        let pending = try taskOutput(apply(command(.undo, store), in: store))
        let restored = try taskOutput(apply(command(.undo, store), in: store))
        XCTAssertEqual(restored.document.blocks, original.document.blocks)
        XCTAssertEqual(restored.definition.title, original.definition.title)
        XCTAssertEqual(restored.occurrence, pending.occurrence)
        XCTAssertNotNil(restored.occurrence.facts.last?.restoration)
        let redone = try taskOutput(apply(command(.redo, store), in: store))
        XCTAssertEqual(redone.document.blocks, edited.document.blocks)
        XCTAssertEqual(redone.occurrence, pending.occurrence)
    }

    func testRecycledBookmarkStopsUndoBeforeWriting() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let object = DomainExamples.numberedObject(80)
        let target = ContentReference.current(try recycleBookmark(store))
        let block = try referenceBlock(owner: object, target: target, kind: .object)
        let record = try seedRecord(store, object: object, blocks: [DocumentExamples.paragraph(0, "Retained body"), block])
        let changed = try editRecord(record, title: nil, day: record.metadata.day, edits: [.remove(block.id)], in: store)
        let before = try store.readBusinessHistory(), candidate = try command(.undo, store)
        XCTAssertEqual(try store.commitBusinessHistory(candidate), .rejected(.referenceUnavailable))
        XCTAssertEqual(try store.readRecord(object), changed)
        XCTAssertEqual(try store.readBusinessHistory(), before)
        XCTAssertNil(try store.resolveBusinessHistory(candidate.reference))
    }

    func testUndoCanRestoreFixedSelfLinkToItsIssuedEarlierVersion() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let object = DomainExamples.numberedObject(81), initial = ContentRevision.fresh()
        let fixed = ContentReference.fixed(.init(object: object, contentRevision: initial))
        let block = try referenceBlock(owner: object, target: fixed, kind: .object)
        let original = try seedRecord(store, object: object, blocks: [DocumentExamples.paragraph(0, "Retained body"), block],
            revision: initial)
        let changed = try editRecord(original, title: nil, day: original.metadata.day, edits: [.remove(block.id)], in: store)
        let later = ContentReference.fixed(changed.document.version)
        let laterBlock = try referenceBlock(owner: object, target: later, kind: .object)
        let candidate = try ContentDocument(owner: changed.document.owner, revision: .fresh(), blocks: changed.document.blocks + [laterBlock])
        XCTAssertNoThrow(try store.queue.read { db in
            try store.validateRestoredReferences(from: changed.document, to: candidate, in: db)
        })
        let restored = try recordOutput(apply(command(.undo, store), in: store))
        XCTAssertNotEqual(restored.document.revision, initial)
        XCTAssertEqual(restored.document.relations.map(\.target), [fixed])
        XCTAssertEqual(try store.readLocation(fixed, position: .object).object.document, original.document)
    }

    func testSelfReferenceCannotPointAtARevisionThatWasNeverIssued() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let object = DomainExamples.numberedObject(83)
        let original = try seedRecord(store, object: object, blocks: [DocumentExamples.paragraph(0, "Current body")])
        let target = ContentReference.fixed(.init(object: object, contentRevision: .fresh()))
        let block = try referenceBlock(owner: object, target: target, kind: .object)
        let edit = try RecordPersistenceExamples.edit(original, edits: [.insert(block, before: nil)])
        let request = RecordPersistenceExamples.operation(.edit(edit))
        XCTAssertEqual(try store.commitRecord(request), .rejected(.referenceUnavailable))
        XCTAssertNil(try store.resolveRecord(request.reference))
        XCTAssertEqual(try store.readRecord(object), original)
    }

    func testPrimitiveAndAggregateCannotReissueOldContentOrDefinitionRevisions() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let value = try TaskAggregateExamples.snapshot(99), object = value.definition.reference.object
        try store.createTask(value.definition, occurrence: value.occurrence)
        try store.createDocument(value.document)
        let nextDefinition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "New title", kind: .oneTime)
        try store.updateDefinition(nextDefinition, expectedRevision: value.definition.reference.revision)
        XCTAssertThrowsError(try store.updateDefinition(value.definition, expectedRevision: nextDefinition.reference.revision))
        let unused = ContentRevision.fresh(), block = value.document.blocks[0].id
        let prospective = DocumentEditContext(owner: value.document.owner, expectedRevision: value.document.revision, newRevision: unused)
        let existing = try TaskAggregateExamples.body(value)
        XCTAssertEqual(try store.applyDocument([.replaceText(block, existing)], context: prospective), .noChange(value.document))
        let changed = try store.applyDocument([.replaceText(block, "Real edit")], context: prospective)
        XCTAssertEqual(changed.document.revision, unused)
        XCTAssertThrowsError(try store.applyDocument([.replaceText(block, existing)], context:
            .init(owner: prospective.owner, expectedRevision: unused, newRevision: value.document.revision)))
        let record = try seedRecord(store, object: DomainExamples.numberedObject(88), blocks: [DocumentExamples.paragraph(0, "Original")])
        let updated = try editRecord(record, title: "Edited", day: record.metadata.day, edits: [], in: store)
        let reused = RecordAggregateEdit(metadata: record.metadata, expectedRevision: updated.metadata.reference.revision,
            documentContext: .init(owner: updated.document.owner, expectedRevision: updated.document.revision, newRevision: .fresh()), documentEdits: [])
        XCTAssertEqual(try store.commitRecord(.init(reference: ref(), mutation: .edit(reused))), .rejected(.expectedStateMismatch))
        let head = try store.readBusinessHistory()
        try store.queue.write { db in try db.execute(sql: "DELETE FROM issued_content_revisions WHERE revision=?",
            arguments: [value.definition.reference.revision.rawValue.uuidString]) }
        XCTAssertFalse(head.events.isEmpty)
        XCTAssertThrowsError(try store.readBusinessHistory()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
    }

    private func verifyTaskCycle(_ store: TemporaryTaskStore, task: TaskAggregateSnapshot, done: TaskAggregateSnapshot,
                                 edited: TaskAggregateSnapshot) throws {
        let frozenEdit = try TaskAggregateExamples.request(TaskAggregateExamples.edit(done, title: "Stale change"))
        let guardValue = TaskCompletionTargetRevision(definition: done.definition.reference.revision, document: done.document.revision)
        let frozenCompletion = try LocalTaskRequest(reference: ref(), mutation: .state(.init(reference: done.occurrence.reference,
            command: .complete, context: .init(expectedRevision: done.occurrence.revision, newRevision: .fresh()),
            fact: DomainExamples.fact(600), completionTarget: guardValue)))
        let undo = try command(.undo, store)
        let restored = try taskOutput(apply(undo, in: store))
        XCTAssertEqual(restored.definition.title, task.definition.title)
        XCTAssertEqual(restored.document.blocks, task.document.blocks)
        XCTAssertEqual(restored.occurrence, edited.occurrence)
        XCTAssertNotEqual(restored.definition.reference, task.definition.reference)
        XCTAssertNotEqual(restored.document.version, task.document.version)
        XCTAssertEqual(try store.commit(frozenEdit), .rejected(.expectedStateMismatch))
        XCTAssertEqual(try store.commit(frozenCompletion), .rejected(.expectedStateMismatch))
        XCTAssertNil(try store.resolve(frozenEdit.reference))
        XCTAssertNil(try store.resolve(frozenCompletion.reference))
        let pending = try taskOutput(apply(command(.undo, store), in: store))
        XCTAssertEqual(pending.occurrence.state, .pending)
        XCTAssertEqual(pending.document, restored.document)
        let completed = try taskOutput(apply(command(.redo, store), in: store))
        XCTAssertEqual(completed.occurrence.effectiveState, done.occurrence.effectiveState)
        let redone = try taskOutput(apply(command(.redo, store), in: store))
        XCTAssertEqual(redone.document.blocks, edited.document.blocks)
        XCTAssertEqual(redone.occurrence, completed.occurrence)
        XCTAssertEqual(Array(redone.occurrence.facts.prefix(done.occurrence.facts.count)), done.occurrence.facts)
    }

    func testDocumentCompensationsCannotBecomeOrdinaryOrOCRRequests() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let job = try OCRStoreExamples.seed(store, pages: 1)
        let complete = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job,
            edit: .recordPage(ordinal: 0, result: OCRExamples.result(job.definition, ordinal: 0)))))
        let task = try TaskAggregateExamples.snapshot(11)
        _ = try store.commit(.init(reference: ref(), mutation: .create(task)))
        _ = try store.commit(TaskAggregateExamples.request(TaskAggregateExamples.edit(task)))
        let undoTask = try command(.undo, store)
        _ = try apply(undoTask, in: store)
        let record = try seedRecord(store, object: DomainExamples.numberedObject(45), blocks: [DocumentExamples.paragraph(0, "Content")])
        _ = try editRecord(record, title: "Edited", day: record.metadata.day, edits: [], in: store)
        let undoRecord = try command(.undo, store)
        _ = try apply(undoRecord, in: store)
        let drafts = try store.queue.read { db in
            let task = try XCTUnwrap(TaskRequestRecord.read(undoTask.reference, in: db, scope: DomainExamples.scope)).request
            let record = try XCTUnwrap(RecordRequestRecord.read(undoRecord.reference, in: db, scope: DomainExamples.scope)).request
            return (task, record)
        }
        XCTAssertEqual(try store.commit(drafts.0), .rejected(.invalidInput))
        XCTAssertEqual(try store.commitRecord(drafts.1), .rejected(.invalidInput))
        XCTAssertEqual(try store.resolve(undoTask.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.resolveRecord(undoRecord.reference), .rejected(.requestIdentityMismatch))
        let before = try store.readBusinessHistory()
        for target in [OCRTargetRequest.task(drafts.0), .record(drafts.1)] {
            let binding = OCRStoreExamples.change(complete, edit: .bindTarget(target))
            XCTAssertEqual(try store.commitOCR(binding), .rejected(.invalidInput))
            XCTAssertNil(try store.resolveOCR(binding.reference))
        }
        XCTAssertEqual(try store.readOCRJob(job.definition.reference), complete)
        XCTAssertEqual(try store.readBusinessHistory(), before)
    }

    private func seedResource(_ store: TemporaryTaskStore) throws -> ContentVersionRef {
        let request = ref(), version = ContentVersionRef(object: DomainExamples.numberedObject(71), contentRevision: .fresh())
        let content = try store.stageResource(.init(request: request, version: version, filename: "reference.txt", mediaType: "text/plain",
            data: Data("synthetic bytes".utf8)))
        let time = try DomainExamples.instant(10)
        let metadata = try ResourceMetadata(reference: .init(object: version.object, revision: .fresh()), name: "Reference",
            createdAt: time, modifiedAt: time)
        guard case .committed = try store.commitResource(.init(reference: request, mutation: .create(.init(metadata: metadata, content: content)))) else {
            throw TaskPersistenceError.corruptRecord
        }
        return version
    }

    private func seedTableRecord(_ store: TemporaryTaskStore, resource: ContentReference) throws -> RecordAggregateSnapshot {
        let owner = DomainExamples.numberedObject(72), column = TableColumnID.fresh(), second = TableColumnID.fresh()
        let rows = [DocumentTableRow(id: .fresh(), cells: [.init(column: column, text: "one"), .init(column: second, text: "three")]),
            DocumentTableRow(id: .fresh(), cells: [.init(column: column, text: "two"), .init(column: second, text: "four")])]
        let table = try ContentBlock(id: .fresh(), content: .table(.init(columns: [column, second], rows: rows)))
        return try seedRecord(store, object: owner, blocks: [table, referenceBlock(owner: owner, target: resource, kind: .resource)])
    }

    private func referenceBlock(owner: ObjectRef, target: ContentReference, kind: DocumentReferenceKind) throws -> ContentBlock {
        let id = BodyBlockID.fresh(), relation = try RelationRef(id: .fresh(), source: .init(owner: owner, position: .block(id)), target: target)
        return try .init(id: id, content: .reference(kind: kind, relation: relation))
    }

    private func seedRecord(_ store: TemporaryTaskStore, object: ObjectRef, blocks: [ContentBlock],
                            revision: ContentRevision = .fresh()) throws -> RecordAggregateSnapshot {
        let metadata = try RecordPersistenceExamples.metadata(object, title: nil)
        let document = try ContentDocument(owner: .init(object: object, kind: .record), revision: revision, blocks: blocks)
        let value = try RecordAggregateSnapshot(metadata: metadata, document: document)
        return try RecordPersistenceExamples.output(store.commitRecord(.init(reference: ref(), mutation: .create(value))))
    }

    private func editRecord(_ prior: RecordAggregateSnapshot, title: String?, day: CivilDate, edits: [DocumentEdit],
                            revision: ContentRevision = .fresh(), in store: TemporaryTaskStore) throws -> RecordAggregateSnapshot {
        let old = prior.metadata
        let metadata = try RecordMetadata(reference: .init(object: old.reference.object, revision: .fresh()), title: title, day: day,
            createdAt: old.createdAt, modifiedAt: DomainExamples.instant(20))
        let edit = RecordAggregateEdit(metadata: metadata, expectedRevision: old.reference.revision,
            documentContext: .init(owner: prior.document.owner, expectedRevision: prior.document.revision, newRevision: revision), documentEdits: edits)
        return try RecordPersistenceExamples.output(store.commitRecord(.init(reference: ref(), mutation: .edit(edit))))
    }

    private func recycleBookmark(_ store: TemporaryTaskStore) throws -> ObjectRef {
        let object = DomainExamples.numberedObject(95), at = try DomainExamples.instant(10)
        let bookmark = try BookmarkSnapshot(reference: .init(object: object, revision: .fresh()), url: "https://example.test/bookmarked",
            title: "Bookmark", notes: "", createdAt: at, modifiedAt: at)
        _ = try store.commitBookmark(.init(reference: ref(), mutation: .create(bookmark)))
        let edit = BookmarkStatusEdit(object: object, expected: bookmark.reference.revision, revision: .fresh(), modifiedAt: at, recycled: true,
            effectiveAt: at)
        _ = try store.commitBookmark(.init(reference: ref(), mutation: .setRecycled(edit)))
        return object
    }

    private func command(_ direction: BusinessHistoryDirection, _ store: TemporaryTaskStore) throws -> BusinessHistoryCommand {
        let history = try store.readBusinessHistory()
        guard case .ready(let head) = history.availability(direction) else { throw TaskPersistenceError.corruptRecord }
        return try .init(reference: ref(), direction: direction, candidate: head, newRevision: .fresh(),
            newContentRevision: head.current.document.map { _ in .fresh() }, time: DomainExamples.instant(Double(history.total) + 400))
    }

    private func apply(_ command: BusinessHistoryCommand, in store: TemporaryTaskStore) throws -> BusinessHistoryOutput {
        guard case .committed(let receipt) = try store.commitBusinessHistory(command) else { throw TaskPersistenceError.corruptRecord }
        return receipt.output.output
    }

    private func recordOutput(_ value: BusinessHistoryOutput) throws -> RecordAggregateSnapshot {
        guard case .recordContent(let record) = value else { throw TaskPersistenceError.corruptRecord }; return record
    }

    private func taskOutput(_ value: BusinessHistoryOutput) throws -> TaskAggregateSnapshot {
        switch value {
        case .taskDescription(let task), .occurrence(let task): return task
        default: throw TaskPersistenceError.corruptRecord
        }
    }

    private func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
}
