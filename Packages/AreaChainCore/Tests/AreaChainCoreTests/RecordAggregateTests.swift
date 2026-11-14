import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class RecordAggregateTests: XCTestCase {
    func testCreateRichRecordEditAndCloseReopenPreserveMetadataStructureAndOriginalReceipt() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let ordinary = try RecordPersistenceExamples.snapshot(title: nil)
        let original = try RecordAggregateSnapshot(metadata: ordinary.metadata, document: DocumentPersistenceExamples.rich(ordinary.document.owner))
        let create = RecordPersistenceExamples.operation(.create(original))
        XCTAssertEqual(try RecordPersistenceExamples.output(store.commitRecord(create)), original)
        XCTAssertNil(try store.readObjectDocument(original.metadata.reference.object)?.title)
        let edit = try RecordPersistenceExamples.edit(original, title: "独立标题", edits: [
            .replaceText(DocumentExamples.block(0), "更新正文"), .move(DocumentExamples.block(9), before: DocumentExamples.block(0)),
            .table(DocumentExamples.block(9), .setCell(row: DocumentExamples.row(0), column: DocumentExamples.column(0), text: "中\n英"))])
        let update = RecordPersistenceExamples.operation(.edit(edit))
        let saved = try RecordPersistenceExamples.output(store.commitRecord(update))
        XCTAssertEqual(saved.metadata.createdAt, original.metadata.createdAt)
        XCTAssertEqual(saved.metadata.modifiedAt, try DomainExamples.instant(20))
        XCTAssertEqual(saved.document.blocks.first?.id, DocumentExamples.block(9))
        XCTAssertEqual(saved.document.relations, original.document.relations)
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        XCTAssertEqual(try reopened.readRecord(original.metadata.reference.object), saved)
        XCTAssertEqual(try reopened.readRecordTarget(.name("独立标题")), saved)
        XCTAssertEqual(try RecordPersistenceExamples.output(XCTUnwrap(reopened.resolveRecord(create.reference))), original)
        XCTAssertEqual(try RecordPersistenceExamples.output(reopened.commitRecord(update)), saved)
        XCTAssertEqual(try reopened.readRecord(original.metadata.reference.object), saved)
    }

    func testNoChangeAndReplayKeepOriginalModificationTimeAfterAnotherEdit() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let original = try RecordPersistenceExamples.snapshot()
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(original)))
        let proposal = try RecordPersistenceExamples.edit(original, modified: 999)
        let noChange = RecordPersistenceExamples.operation(.edit(proposal))
        guard case .noChange(let receipt) = try store.commitRecord(noChange) else { return XCTFail("应记录无变化结果") }
        XCTAssertEqual(receipt.output, original)
        XCTAssertEqual(receipt.output.metadata.modifiedAt, original.metadata.modifiedAt)
        let changed = try RecordPersistenceExamples.output(store.commitRecord(RecordPersistenceExamples.operation(.edit(
            RecordPersistenceExamples.edit(original, title: "Later", modified: 1_000)))))
        XCTAssertEqual(try store.commitRecord(noChange), .noChange(receipt))
        XCTAssertEqual(try store.readRecord(original.metadata.reference.object), changed)
        let wrong = RecordPersistenceExamples.operation(.edit(try RecordPersistenceExamples.edit(original, title: "Wrong")), reference: noChange.reference)
        XCTAssertEqual(try store.commitRecord(wrong), .rejected(.requestIdentityMismatch))
    }

    func testMetadataAndBodyHaveIndependentCASChecksButCommitAsOneGroup() throws {
        for part in ["metadata", "body"] {
            let fixture = try TaskStoreExamples(), first = try fixture.open()
            let initial = try RecordPersistenceExamples.snapshot()
            _ = try first.commitRecord(RecordPersistenceExamples.operation(.create(initial)))
            let second = try fixture.open(); defer { try? first.close(); try? second.close() }
            let stale = try RecordPersistenceExamples.edit(initial, title: "A", edits: [.replaceText(DocumentExamples.block(0), "A body")])
            let externalEdits: [DocumentEdit] = part == "body" ? [.replaceText(DocumentExamples.block(0), "B body")] : []
            let saved = try RecordPersistenceExamples.output(second.commitRecord(RecordPersistenceExamples.operation(.edit(
                RecordPersistenceExamples.edit(initial, title: "B", edits: externalEdits)))))
            XCTAssertEqual(try first.commitRecord(RecordPersistenceExamples.operation(.edit(stale))), .rejected(.expectedStateMismatch))
            XCTAssertEqual(try first.readRecord(initial.metadata.reference.object), saved)
            let wrongBody = RecordAggregateEdit(metadata: saved.metadata, expectedRevision: saved.metadata.reference.revision,
                documentContext: .init(owner: saved.document.owner, expectedRevision: .fresh(), newRevision: .fresh()), documentEdits: [])
            XCTAssertEqual(try first.commitRecord(RecordPersistenceExamples.operation(.edit(wrongBody))), .rejected(.expectedStateMismatch))
        }
    }

    func testListsUseCreationTimeNotModificationTimeAndNamesRequireExplicitTitles() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let oldest = try RecordPersistenceExamples.snapshot(0, title: "Same", created: 10)
        let middle = try RecordPersistenceExamples.snapshot(1, title: "Same", created: 20)
        let newest = try RecordPersistenceExamples.snapshot(2, created: 30)
        for value in [oldest, middle, newest] { _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(value))) }
        let changed = try RecordPersistenceExamples.output(store.commitRecord(RecordPersistenceExamples.operation(.edit(
            RecordPersistenceExamples.edit(oldest, title: "Same", edits: [.replaceText(DocumentExamples.block(0), "changed")], modified: 500)))))
        let first = try store.listRecords(limit: 2)
        let last = try store.listRecords(limit: 2, after: first.next)
        XCTAssertEqual(first.items + last.items, [newest, middle, changed]); XCTAssertNil(last.next)
        XCTAssertThrowsError(try store.readRecordTarget(.name("Same"))) { XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousName) }
        XCTAssertThrowsError(try store.readRecordTarget(.name("record body e\u{301}\n中文"))) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .missingTarget)
        }
        XCTAssertEqual(try store.readRecordTarget(.reference(newest.metadata.reference.object)), newest)
    }

    func testEmptyContentOptionalTitlePrivateIntentsAndImmutableCreationTime() throws {
        let original = try RecordPersistenceExamples.snapshot()
        let empty = try ContentDocument(owner: original.document.owner, revision: .fresh(), blocks: [])
        XCTAssertThrowsError(try RecordAggregateSnapshot(metadata: original.metadata, document: empty)) {
            XCTAssertEqual($0 as? RecordValidation, .emptyContent)
        }
        let titled = RecordMetadata(reference: original.metadata.reference, title: "Title only", day: original.metadata.day,
            createdAt: original.metadata.createdAt, modifiedAt: original.metadata.modifiedAt)
        XCTAssertNoThrow(try RecordAggregateSnapshot(metadata: titled, document: empty))
        let privateValue = try RecordPersistenceExamples.snapshot(protection: .private)
        XCTAssertThrowsError(try RecordAggregatePreparation.apply(.create(privateValue), current: nil)) {
            XCTAssertEqual($0 as? RecordValidation, .unsupportedProtection)
        }
        XCTAssertThrowsError(try RecordAggregatePreparation.apply(.edit(RecordPersistenceExamples.edit(privateValue)), current: privateValue)) {
            XCTAssertEqual($0 as? RecordValidation, .unsupportedProtection)
        }
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        XCTAssertThrowsError(try store.commitRecord(RecordPersistenceExamples.operation(.create(privateValue)))) {
            XCTAssertEqual($0 as? RecordValidation, .unsupportedProtection)
        }
        XCTAssertNil(try store.readRecord(privateValue.metadata.reference.object))
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(original)))
        let changedCreation = RecordMetadata(reference: .init(object: original.metadata.reference.object, revision: .fresh()), title: nil,
            day: original.metadata.day, createdAt: try DomainExamples.instant(999), modifiedAt: try DomainExamples.instant(999))
        let invalid = RecordAggregateEdit(metadata: changedCreation, expectedRevision: original.metadata.reference.revision,
            documentContext: .init(owner: original.document.owner, expectedRevision: original.document.revision, newRevision: .fresh()), documentEdits: [])
        XCTAssertEqual(try store.commitRecord(RecordPersistenceExamples.operation(.edit(invalid))), .rejected(.invalidInput))
        XCTAssertEqual(try store.readRecord(original.metadata.reference.object), original)
    }
}
