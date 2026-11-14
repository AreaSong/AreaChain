import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

enum OCRStoreExamples {
    static func request(_ mutation: LocalOCRMutation, reference: CommitRequestRef? = nil) -> LocalOCRRequest {
        .init(reference: reference ?? RecordPersistenceExamples.request(DomainExamples.scope.library), mutation: mutation)
    }
    static func output(_ outcome: CommitOutcome<OCRJobSnapshot>) throws -> OCRJobSnapshot {
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt): return receipt.output
        case .noChange(let receipt): return receipt.output
        default: XCTFail("未取得明确OCR保存结果"); throw TaskPersistenceError.unavailable
        }
    }
    static func seed(_ store: TemporaryTaskStore, pages: Int = 3) throws -> OCRJobSnapshot {
        let (request, resource) = try ResourceExamples.stage(store)
        _ = try store.commitResource(request)
        let definition = try OCRExamples.definition(pages: pages, source: resource.content.reference)
        return try output(store.commitOCR(self.request(.create(definition, revision: .fresh()))))
    }
    static func change(_ snapshot: OCRJobSnapshot, edit: OCRJobEdit, reference: CommitRequestRef? = nil) -> LocalOCRRequest {
        request(.edit(.init(reference: snapshot.definition.reference, expectedRevision: snapshot.revision, newRevision: .fresh(), edit: edit)),
            reference: reference)
    }
}
