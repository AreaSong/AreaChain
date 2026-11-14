import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

/// 旧正文回归显式提供合成记录元数据；产品入口不能从正文猜这些值。
enum RecordPersistenceExamples {
    static func metadata(_ object: ObjectRef, revision: ObjectRevision = .fresh(), title: String? = "Fixture record",
                         modified: Double = 10) throws -> RecordMetadata {
        try .init(reference: .init(object: object, revision: revision), title: title,
            day: .init(year: 2026, month: 11, day: 14), createdAt: DomainExamples.instant(10), modifiedAt: DomainExamples.instant(modified))
    }
    static func request(_ library: LibraryID) -> CommitRequestRef { .init(library: library, invocation: .fresh(), request: .fresh()) }
    static func output(_ outcome: CommitOutcome<RecordAggregateSnapshot>) throws -> RecordAggregateSnapshot {
        switch outcome {
        case .committed(let value), .alreadyCommitted(let value): return value.output
        case .noChange(let value): return value.output
        case .rejected(.expectedStateMismatch): throw TaskPersistenceError.staleRevision
        case .rejected(.scopeMismatch): throw TaskPersistenceError.wrongLibrary
        case .rejected(.invalidInput): throw DocumentPersistenceError.invalidDocument
        default: throw TaskPersistenceError.unavailable
        }
    }
}

extension DocumentPersistencePort {
    func fixtureCreateDocument(_ document: ContentDocument) throws {
        guard document.owner.kind == .record, let records = self as? any RecordPersistencePort else {
            return try createDocument(document)
        }
        let metadata = try RecordPersistenceExamples.metadata(document.owner.object)
        let request = LocalRecordRequest(reference: RecordPersistenceExamples.request(document.owner.object.library),
                                        mutation: .create(try .init(metadata: metadata, document: document)))
        let outcome = try records.commitRecord(request)
        if case .rejected(.expectedStateMismatch) = outcome { throw TaskPersistenceError.duplicateIdentity }
        let saved = try RecordPersistenceExamples.output(outcome)
        XCTAssertEqual(saved.document, document)
    }

    func fixtureApplyDocument(_ edits: [DocumentEdit], context: DocumentEditContext) throws -> DocumentMutation {
        guard context.owner.kind == .record, let records = self as? any RecordPersistencePort else {
            return try applyDocument(edits, context: context)
        }
        guard let current = try records.readRecord(context.owner.object) else { throw TaskPersistenceError.missingObject }
        let old = current.metadata
        let replacement = RecordMetadata(reference: .init(object: old.reference.object, revision: .fresh()), title: old.title,
            day: old.day, createdAt: old.createdAt, modifiedAt: try DomainExamples.instant(20), protection: old.protection)
        let request = LocalRecordRequest(reference: RecordPersistenceExamples.request(context.owner.object.library), mutation: .edit(.init(
            metadata: replacement, expectedRevision: old.reference.revision, documentContext: context, documentEdits: edits)))
        let outcome = try records.commitRecord(request)
        if case .rejected(.invalidInput) = outcome {
            // 新聚合结果为类型化拒绝；旧正文用例继续核对同一 Domain 原因及未变的持久值。
            _ = try current.document.applying(edits, context: context)
        }
        let saved = try RecordPersistenceExamples.output(outcome)
        let result = try current.document.applying(edits, context: context)
        XCTAssertEqual(result.document, saved.document)
        return result
    }
}

extension RecordPersistenceExamples {
    static func snapshot(_ index: Int = 0, title: String? = nil, created: Double = 10,
                         protection: RecordProtection = .ordinary) throws -> RecordAggregateSnapshot {
        let object = DomainExamples.numberedObject(20_000 + index)
        let instant = try DomainExamples.instant(created)
        return try .init(metadata: .init(reference: .init(object: object, revision: .fresh()), title: title,
            day: .init(year: 2026, month: 11, day: 14), createdAt: instant, modifiedAt: instant, protection: protection),
            document: .init(owner: .init(object: object, kind: .record), revision: .fresh(),
                blocks: [DocumentExamples.paragraph(0, "record body e\u{301}\n中文")]))
    }
    static func edit(_ current: RecordAggregateSnapshot, title: String? = nil, edits: [DocumentEdit] = [],
                     modified: Double = 20, protection: RecordProtection = .ordinary) throws -> RecordAggregateEdit {
        let old = current.metadata
        return try .init(metadata: .init(reference: .init(object: old.reference.object, revision: .fresh()), title: title,
            day: old.day, createdAt: old.createdAt, modifiedAt: DomainExamples.instant(modified), protection: protection),
            expectedRevision: old.reference.revision, documentContext: .init(owner: current.document.owner,
                expectedRevision: current.document.revision, newRevision: .fresh()), documentEdits: edits)
    }
    static func operation(_ mutation: LocalRecordMutation, reference: CommitRequestRef? = nil) -> LocalRecordRequest {
        .init(reference: reference ?? request(DomainExamples.scope.library), mutation: mutation)
    }
}
