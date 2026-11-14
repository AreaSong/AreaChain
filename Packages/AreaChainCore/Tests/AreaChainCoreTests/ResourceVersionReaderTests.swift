import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class ResourceVersionReaderTests: XCTestCase {
    private struct LargeSource: ResourceByteSource {
        let byteCount = ResourceStageInput.maximumInlineByteCount + 1
        func read(offset: Int, maximumByteCount: Int) throws -> Data {
            guard maximumByteCount <= ResourceVersionRead.maximumReadByteCount else { throw ResourceValidation.byteBudget }
            return Data(repeating: 0x61, count: min(maximumByteCount, byteCount - offset))
        }
    }
    func testFixedVersionUsesOneVerifiedBoundedReaderBeyondInlineBudget() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let reference = RecordPersistenceExamples.request(DomainExamples.scope.library), object = DomainExamples.numberedObject(49_999)
        let content = try store.stageResource(.init(request: reference, version: .init(object: object, contentRevision: .fresh()),
            filename: "large.dat", mediaType: "application/octet-stream", source: LargeSource()))
        let instant = try DomainExamples.instant(10)
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: "Large", createdAt: instant, modifiedAt: instant)
        _ = try store.commitResource(.init(reference: reference, mutation: .create(.init(metadata: metadata, content: content))))
        let read = try store.openResourceVersion(content.reference)
        XCTAssertEqual(read.content, content); XCTAssertEqual(read.source.byteCount, LargeSource().byteCount)
        XCTAssertEqual(try read.source.read(offset: content.byteCount - 1, maximumByteCount: 1), Data([0x61]))
        XCTAssertEqual(try read.source.read(offset: content.byteCount, maximumByteCount: 1), Data())
        XCTAssertThrowsError(try read.source.read(offset: 0, maximumByteCount: ResourceVersionRead.maximumReadByteCount + 1))
        XCTAssertThrowsError(try read.source.read(offset: -1, maximumByteCount: 1))
    }
    func testCurrentChangesNeverRetargetFixedReaderAndSameLengthMutationIsRejected() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let (request, original) = try ResourceExamples.stage(store); _ = try store.commitResource(request)
        let reader = try store.openResourceVersion(original.content.reference)
        let next = RecordPersistenceExamples.request(DomainExamples.scope.library)
        let version = try store.stageResource(.init(request: next,
            version: .init(object: original.metadata.reference.object, contentRevision: .fresh()), filename: "new", mediaType: "text/plain",
            data: Data("new content".utf8)))
        let metadata = try ResourceMetadata(reference: .init(object: original.metadata.reference.object, revision: .fresh()), name: "new",
            createdAt: original.metadata.createdAt, modifiedAt: DomainExamples.instant(20))
        _ = try store.commitResource(.init(reference: next, mutation: .edit(.init(metadata: metadata,
            expectedRevision: original.metadata.reference.revision, content: version))))
        XCTAssertEqual(try reader.source.read(offset: 0, maximumByteCount: 30), Data("synthetic file".utf8))
        try Data(repeating: 0x62, count: original.content.byteCount).write(to: ResourceExamples.blob(fixture, original.content))
        XCTAssertThrowsError(try reader.source.read(offset: 0, maximumByteCount: 1)) { XCTAssertEqual($0 as? ResourceValidation, .corruptBytes) }
        XCTAssertThrowsError(try reader.source.read(offset: original.content.byteCount, maximumByteCount: 1))
        XCTAssertThrowsError(try store.openResourceVersion(original.content.reference))
    }
    func testWrongScopeUnavailableVersionAndSymlinkNeverReturnBytes() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let (request, original) = try ResourceExamples.stage(store); _ = try store.commitResource(request)
        XCTAssertThrowsError(try store.openResourceVersion(.init(object: .init(library: .fresh(), object: .fresh()), contentRevision: .fresh()))) {
            XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary)
        }
        XCTAssertThrowsError(try store.openResourceVersion(.init(object: original.metadata.reference.object, contentRevision: .fresh()))) {
            XCTAssertEqual($0 as? ResourceValidation, .versionUnavailable)
        }
        let blob = ResourceExamples.blob(fixture, original.content), outside = fixture.root.appendingPathComponent("outside")
        try FileManager.default.copyItem(at: blob, to: outside); try FileManager.default.removeItem(at: blob)
        try FileManager.default.createSymbolicLink(at: blob, withDestinationURL: outside)
        XCTAssertThrowsError(try store.openResourceVersion(original.content.reference)) { XCTAssertEqual($0 as? ResourceValidation, .invalidLocation) }
    }
}
