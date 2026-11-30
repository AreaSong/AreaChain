import ApplicationCore
import CoreContracts
import Domain
import GRDB
@testable import LocalData
import XCTest

final class OCRTaskDescriptionTests: XCTestCase {
    func testBoundDescriptionSurvivesCorrectionReopenAndBusinessHistoryWithoutAddingAnExecution() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open()
        let initial = try seedTask(first)
        let job = try correctedJob(first)
        let object = initial.definition.reference.object, jobRef = job.definition.reference
        let originalRule = try first.readRecurringTask(.definition(object))
        let append = try prepared(job, target: initial)
        XCTAssertNil(try first.resolveOCR(append.reference))
        XCTAssertEqual(try first.commitOCRTaskDescription(job: jobRef, request: append.reference), .rejected(.requestIdentityMismatch))
        let bind = OCRStoreExamples.change(job, edit: .bindTarget(.taskDescription(append)))
        let binding = try XCTUnwrap(OCRStoreExamples.output(first.commitOCR(bind)).bindings.last)
        XCTAssertEqual(binding.sourceRevision, job.revision)
        XCTAssertEqual(binding.request, .taskDescription(append))
        XCTAssertNil(try first.resolveOCRTaskDescription(job: jobRef, request: append.reference))
        XCTAssertEqual(try first.commitTaskDefinition(append.request), .rejected(.requestIdentityMismatch))
        let another = try correctedJob(first, source: job.pages[0].input.source)
        let reused = try prepared(another, target: initial, reference: append.reference)
        XCTAssertEqual(try first.commitOCR(OCRStoreExamples.change(another, edit: .bindTarget(.taskDescription(reused)))), .rejected(.invalidInput))
        XCTAssertEqual(try first.commitOCRTaskDescription(job: another.definition.reference, request: append.reference), .rejected(.requestIdentityMismatch))
        let later = try OCRStoreExamples.output(first.commitOCR(OCRStoreExamples.change(try XCTUnwrap(first.readOCRJob(jobRef)),
            edit: .revisePage(ordinal: 0, text: "Later source correction"))))
        XCTAssertEqual(later.bindings, [binding])
        try first.close()

        let store = try fixture.open(); defer { try? store.close() }
        let receipt = try committed(store.commitOCRTaskDescription(job: jobRef, request: append.reference))
        let saved = receipt.output
        XCTAssertTrue(append.confirms(saved))
        XCTAssertEqual(saved.definition, initial.definition)
        XCTAssertEqual(Array(saved.document.blocks.prefix(initial.document.blocks.count)), initial.document.blocks)
        XCTAssertTrue(saved.document.blocks.contains { $0.content == .paragraph("Corrected source text") })
        XCTAssertFalse(saved.document.blocks.contains { $0.content == .paragraph("Later source correction") })
        XCTAssertEqual(saved.document.relations.map(\.target), job.pages.map { .fixed($0.input.source) })
        XCTAssertEqual(try store.readRecurringTask(.definition(object)), originalRule)
        XCTAssertEqual(try occurrenceCount(store), 0)
        XCTAssertEqual(try store.resolveTaskDefinition(append.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.commitTaskDefinition(append.request), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.commitOCRTaskDescription(job: jobRef, request: append.reference), .alreadyCommitted(receipt))
        XCTAssertEqual(try store.resolveOCRTaskDescription(job: jobRef, request: append.reference), .alreadyCommitted(receipt))
        let undone = try history(.undo, in: store)
        XCTAssertEqual(undone.document.blocks, initial.document.blocks)
        let redone = try history(.redo, in: store)
        XCTAssertEqual(redone.document.blocks, saved.document.blocks)
        XCTAssertEqual(redone.definition, initial.definition)
        XCTAssertEqual(try occurrenceCount(store), 0)
        XCTAssertEqual(try store.resolveOCRTaskDescription(job: jobRef, request: append.reference), .alreadyCommitted(receipt))
        XCTAssertEqual(try store.readTaskDefinitionContent(.definition(object)), redone)
        XCTAssertEqual(try store.readLocation(.fixed(saved.document.version), position: .object).object.document, saved.document)
        XCTAssertEqual(try store.readLocation(.fixed(initial.document.version), position: .object).object.document, initial.document)
    }

    func testBindingRejectsMismatchedPageTextFixedSourceAndDefinitionRevision() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let target = try seedTask(store), job = try correctedJob(store)
        let valid = try prepared(job, target: target)
        let edit = valid.request.edit
        var wrongText = edit.documentEdits
        wrongText[1] = try .insert(.init(id: .fresh(), content: .paragraph("Invented text")), before: nil)
        var wrongSource = edit.documentEdits
        let block = BodyBlockID.fresh()
        let relation = try RelationRef(id: .fresh(), source: .init(owner: target.document.owner.object, position: .block(block)),
            target: .fixed(.init(object: job.pages[0].input.source.object, contentRevision: .fresh())))
        wrongSource[2] = try .insert(.init(id: block, content: .reference(kind: .resource, relation: relation)), before: nil)
        for rewrite in [Array(edit.documentEdits.dropLast()), wrongText, wrongSource, [.replaceText(target.document.blocks[0].id, "Replace existing")]] {
            let spoof = try OCRTaskDescriptionAppend(request: .init(reference: valid.reference,
                edit: .init(expected: edit.expected, newRevision: edit.newRevision, documentContext: edit.documentContext, documentEdits: rewrite)))
            XCTAssertEqual(try store.commitOCR(OCRStoreExamples.change(job, edit: .bindTarget(.taskDescription(spoof)))), .rejected(.invalidInput))
        }
        XCTAssertThrowsError(try OCRTaskDescriptionAppend(request: .init(reference: valid.reference,
            edit: .init(expected: edit.expected, newRevision: .fresh(), title: "Not an output", documentContext: edit.documentContext,
                documentEdits: edit.documentEdits))))
        let stale = try OCRTaskDescriptionAppend(request: .init(reference: valid.reference,
            edit: .init(expected: .init(object: edit.expected.object, revision: .fresh()), newRevision: .fresh(),
                documentContext: edit.documentContext, documentEdits: edit.documentEdits)))
        XCTAssertEqual(try store.commitOCR(OCRStoreExamples.change(job, edit: .bindTarget(.taskDescription(stale)))),
            .rejected(.expectedStateMismatch))
        XCTAssertEqual(try store.readOCRJob(job.definition.reference), job)
        XCTAssertEqual(try store.readTaskDefinitionContent(.definition(target.definition.reference.object)), target)
        XCTAssertEqual(try occurrenceCount(store), 0)
    }

    func testPublishedChildCannotBecomeAnOrdinaryReceiptWhenTheOCRBindingIsStripped() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let target = try seedTask(store), job = try correctedJob(store)
        let append = try prepared(job, target: target)
        let bind = OCRStoreExamples.change(job, edit: .bindTarget(.taskDescription(append)))
        _ = try OCRStoreExamples.output(store.commitOCR(bind))
        _ = try committed(store.commitOCRTaskDescription(job: job.definition.reference, request: append.reference))
        try store.queue.write { db in
            let claim = try XCTUnwrap(OCRTaskDescriptionClaim.read(append.reference, in: db))
            let source = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT output FROM requests WHERE library=? AND invocation=? AND request=?",
                arguments: [claim.source.library.rawValue.uuidString, claim.source.invocation.rawValue.uuidString,
                    claim.source.request.rawValue.uuidString]))
            try db.execute(sql: "UPDATE ocr_jobs SET revision=?,request_invocation=?,request_id=?,payload=?",
                arguments: [job.revision.rawValue.uuidString, claim.source.invocation.rawValue.uuidString,
                    claim.source.request.rawValue.uuidString, source["output"] as Data])
            try db.execute(sql: "DELETE FROM ocr_task_description_targets")
            try db.execute(sql: "DELETE FROM requests WHERE invocation=? AND request=?",
                arguments: [bind.reference.invocation.rawValue.uuidString, bind.reference.request.rawValue.uuidString])
        }
        XCTAssertThrowsError(try store.resolveTaskDefinition(append.reference)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testPendingDescriptionClaimAndOtherPreparedReservationsDoNotShareARequest() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let content = try seedTask(store), job = try correctedJob(store)
        let another = try correctedJob(store, source: job.pages[0].input.source)
        let legacyRef = ref(), legacy = LocalTaskRequest(reference: legacyRef, mutation: .create(try TaskAggregateExamples.snapshot(470)))
        _ = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(another, edit: .bindTarget(.task(legacy)))))
        let reservedByLegacy = try prepared(job, target: content, reference: legacyRef)
        XCTAssertEqual(try store.commitOCR(OCRStoreExamples.change(job, edit: .bindTarget(.taskDescription(reservedByLegacy)))),
            .rejected(.invalidInput))

        let capture = try CaptureExamples.input()
        _ = try CaptureExamples.prepared(store.prepareCapturedImport(capture, bytes: CaptureExamples.Source()))
        let reservedByCapture = try prepared(job, target: content, reference: capture.reference)
        XCTAssertEqual(try store.commitOCR(OCRStoreExamples.change(job, edit: .bindTarget(.taskDescription(reservedByCapture)))),
            .rejected(.invalidInput))

        let valid = try prepared(job, target: content)
        _ = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job, edit: .bindTarget(.taskDescription(valid)))))
        let waiter = try XCTUnwrap(store.readOCRJob(another.definition.reference))
        let conflictingTask = LocalTaskRequest(reference: valid.reference, mutation: legacy.mutation)
        XCTAssertEqual(try store.commitOCR(OCRStoreExamples.change(waiter, edit: .bindTarget(.task(conflictingTask)))), .rejected(.invalidInput))
        XCTAssertEqual(try store.commit(conflictingTask), .rejected(.requestIdentityMismatch))
        let poison = CaptureExamples.Source(poison: true)
        let same = try CaptureExamples.input(index: 1, reference: valid.reference)
        XCTAssertEqual(try store.prepareCapturedImport(same, bytes: poison), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(poison.reads, 0)
        XCTAssertNil(try store.resolveOCRTaskDescription(job: job.definition.reference, request: valid.reference))
    }

    func testPreviouslyBoundAppendCannotFirstPublishAcrossTaskRecycleAndRestore() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let active = try seedTask(first)
        let object = active.definition.reference.object
        let job = try correctedJob(first), jobRef = job.definition.reference
        let bound = try prepared(job, target: active)
        _ = try OCRStoreExamples.output(first.commitOCR(OCRStoreExamples.change(job, edit: .bindTarget(.taskDescription(bound)))))
        let archived = try committed(second.commitTaskLifecycle(.init(reference: ref(), expected: active.definition.reference,
            revision: .fresh(), recycled: true, effectiveAt: DomainExamples.instant(500)))).output
        XCTAssertEqual(try first.commitOCRTaskDescription(job: jobRef, request: bound.reference), .rejected(.expectedStateMismatch))
        let renewed = try committed(second.commitTaskLifecycle(.init(reference: ref(), expected: archived.definition.reference,
            revision: .fresh(), recycled: false, effectiveAt: DomainExamples.instant(600)))).output
        XCTAssertEqual(try first.commitOCRTaskDescription(job: jobRef, request: bound.reference), .rejected(.expectedStateMismatch))
        XCTAssertNil(try first.resolveOCRTaskDescription(job: jobRef, request: bound.reference))
        XCTAssertEqual(renewed.document, active.document)

        let nextJob = try correctedJob(first, source: job.pages[0].input.source)
        let next = try prepared(nextJob, target: renewed)
        let nextRef = nextJob.definition.reference
        _ = try OCRStoreExamples.output(first.commitOCR(OCRStoreExamples.change(nextJob, edit: .bindTarget(.taskDescription(next)))))
        let completed = try committed(first.commitOCRTaskDescription(job: nextRef, request: next.reference))
        _ = try committed(second.commitTaskLifecycle(.init(reference: ref(), expected: completed.output.definition.reference,
            revision: .fresh(), recycled: true, effectiveAt: DomainExamples.instant(700))))
        XCTAssertEqual(try first.resolveOCRTaskDescription(job: nextRef, request: next.reference), .alreadyCommitted(completed))
        XCTAssertThrowsError(try first.readTaskDefinitionContent(.definition(object)))
    }

    private func seedTask(_ store: TemporaryTaskStore) throws -> TaskDefinitionContent {
        let object = ObjectRef(library: DomainExamples.scope.library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "Review",
            kind: .repeating, priority: .important)
        let document = try ContentDocument(owner: .init(object: object, kind: .taskDescription), revision: .fresh(),
            blocks: [try .init(id: .fresh(), content: .paragraph("Existing content"))])
        let date = try CivilDate(year: 2026, month: 3, day: 2)
        let rule = try TaskRecurrenceRule(revision: .fresh(), track: .fresh(), timeZone: .init("UTC"),
            schedule: .calendar(anchor: date, pattern: .daily, timing: .allDay(dayCount: 1)))
        _ = try committed(store.createRecurringTask(.init(reference: ref(), input: .init(definition: definition, document: document, rule: rule))))
        return try .init(definition: definition, document: document)
    }

    private func correctedJob(_ store: TemporaryTaskStore, source: ContentVersionRef? = nil) throws -> OCRJobSnapshot {
        let job: OCRJobSnapshot
        if let source {
            let definition = try OCRExamples.definition(pages: 1, source: source)
            job = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.request(.create(definition, revision: .fresh()))))
        } else { job = try OCRStoreExamples.seed(store, pages: 1) }
        let read = try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(job,
            edit: .recordPage(ordinal: 0, result: OCRExamples.result(job.definition, ordinal: 0)))))
        return try OCRStoreExamples.output(store.commitOCR(OCRStoreExamples.change(read,
            edit: .revisePage(ordinal: 0, text: "Corrected source text"))))
    }

    private func prepared(_ job: OCRJobSnapshot, target: TaskDefinitionContent, reference: CommitRequestRef? = nil) throws -> OCRTaskDescriptionAppend {
        try OCRRecordPreparation.appendTaskDescription(job: job, reference: reference ?? ref(), target: target,
            newContentRevision: .fresh(), sectionTitles: ["Fixed page"])
    }

    private func history(_ direction: BusinessHistoryDirection, in store: TemporaryTaskStore) throws -> TaskDefinitionContent {
        guard case .ready(let candidate) = try store.readBusinessHistory().availability(direction) else { throw TaskPersistenceError.corruptRecord }
        let receipt = try committed(store.commitBusinessHistory(.init(reference: ref(), direction: direction, candidate: candidate,
            newRevision: .fresh(), newContentRevision: .fresh(), time: DomainExamples.instant(1024))))
        guard case .taskDefinition(let content) = receipt.output.output else { throw TaskPersistenceError.corruptRecord }
        return content
    }

    private func committed<T>(_ value: CommitOutcome<T>) throws -> CommitReceipt<T> {
        guard case .committed(let receipt) = value else { throw TaskPersistenceError.unavailable }
        return receipt
    }

    private func ref() -> CommitRequestRef { .init(library: DomainExamples.scope.library, invocation: .fresh(), request: .fresh()) }
    private func occurrenceCount(_ store: TemporaryTaskStore) throws -> Int {
        try store.queue.read { try XCTUnwrap(Int.fetchOne($0, sql: "SELECT count(*) FROM occurrences")) }
    }
}
