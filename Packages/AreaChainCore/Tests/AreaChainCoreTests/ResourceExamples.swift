import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

enum ResourceExamples {
    static func stage(_ store: TemporaryTaskStore, index: Int = 0, bytes: Data = Data("synthetic file".utf8),
                      request: CommitRequestRef? = nil) throws -> (LocalResourceRequest, ResourceSnapshot) {
        let reference = request ?? RecordPersistenceExamples.request(DomainExamples.scope.library)
        let object = DomainExamples.numberedObject(40_000 + index)
        let content = try store.stageResource(.init(request: reference, version: .init(object: object, contentRevision: .fresh()),
            filename: "../合成.pdf", mediaType: "application/pdf", data: bytes))
        let instant = try DomainExamples.instant(10)
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: "Resource \(index)", notes: "own note 中文",
                                            createdAt: instant, modifiedAt: instant)
        let snapshot = try ResourceSnapshot(metadata: metadata, content: content)
        return (.init(reference: reference, mutation: .create(snapshot)), snapshot)
    }
    static func output(_ outcome: CommitOutcome<ResourceSnapshot>) throws -> ResourceSnapshot {
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt): return receipt.output
        case .noChange(let receipt): return receipt.output
        default: XCTFail("资源未取得明确提交结果"); throw TaskPersistenceError.unavailable
        }
    }
    static func bytesRoot(_ fixture: TaskStoreExamples) -> URL { fixture.url.appendingPathExtension("resources") }
    static func blob(_ fixture: TaskStoreExamples, _ version: ResourceContentVersion) -> URL {
        bytesRoot(fixture).appendingPathComponent("blob-" + version.digest)
    }
}
