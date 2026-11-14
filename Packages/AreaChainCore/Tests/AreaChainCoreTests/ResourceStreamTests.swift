import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class ResourceStreamTests: XCTestCase {
    private struct GeneratedSource: ResourceByteSource {
        let byteCount: Int
        var truncated = false
        func read(offset: Int, maximumByteCount: Int) throws -> Data {
            guard maximumByteCount <= 1024 * 1024 else { throw ResourceValidation.byteBudget }
            if truncated, offset > 0 { return Data() }
            return Data(repeating: 0x61, count: min(maximumByteCount, byteCount - offset))
        }
    }
    func testLargerThanInlineBudgetImportsAndRemainsReferenceableWithoutUnboundedMemoryPreview() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let request = RecordPersistenceExamples.request(DomainExamples.scope.library)
        let object = DomainExamples.numberedObject(49_999), count = ResourceStageInput.maximumInlineByteCount + 1
        let content = try store.stageResource(.init(request: request, version: .init(object: object, contentRevision: .fresh()),
            filename: "large synthetic.dat", mediaType: "application/octet-stream", source: GeneratedSource(byteCount: count)))
        let instant = try DomainExamples.instant(10)
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: "Large synthetic resource",
            createdAt: instant, modifiedAt: instant)
        let snapshot = try ResourceSnapshot(metadata: metadata, content: content)
        _ = try store.commitResource(.init(reference: request, mutation: .create(snapshot)))
        let read = try store.openResource(.current(object))
        XCTAssertEqual(read.content.byteCount, count)
        XCTAssertNil(read.bytes)
        XCTAssertEqual(read.snapshot, snapshot)
        let query = try ContentSearchExamples.search(store, "large synthetic")
        XCTAssertEqual(query.hit(for: object)?.resourceVersion, content.reference)
        XCTAssertEqual(try store.readContentObject(.fixed(content.reference), position: .object), .resource(read))
    }
    func testTruncatedSourceDoesNotPublishResourceOrStageAssociation() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let request = RecordPersistenceExamples.request(DomainExamples.scope.library)
        let object = DomainExamples.numberedObject(49_999)
        XCTAssertThrowsError(try store.stageResource(.init(request: request, version: .init(object: object, contentRevision: .fresh()),
            filename: "truncated", mediaType: "application/octet-stream", source: GeneratedSource(byteCount: 2 * 1024 * 1024, truncated: true)))) {
            XCTAssertEqual($0 as? ResourceValidation, .invalidVersion)
        }
        XCTAssertNil(try store.readResource(object)); XCTAssertNil(try store.resolveResource(request))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: ResourceExamples.bytesRoot(fixture).path)
            .contains { $0.hasPrefix("stage-") })
    }
}
