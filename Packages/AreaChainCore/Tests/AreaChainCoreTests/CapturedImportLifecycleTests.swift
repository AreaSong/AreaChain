import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class CapturedImportLifecycleTests: XCTestCase {
    func testPrepareCloseReopenAndPublishUsesOriginalBytesRequestAndOneObject() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open()
        let input = try CaptureExamples.input(), source = CaptureExamples.Source()
        let prepared = try CaptureExamples.prepared(first.prepareCapturedImport(input, bytes: source))
        XCTAssertNil(prepared.publication)
        XCTAssertNil(try first.readResource(input.metadata.reference.object))
        XCTAssertNil(try first.resolveResource(input.reference))
        XCTAssertGreaterThan(source.reads, 0)
        try first.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        let found = try XCTUnwrap(reopened.readCapturedImport(input.reference))
        XCTAssertEqual(found.request, prepared.request); XCTAssertNil(found.publication)
        XCTAssertEqual(try reopened.listCapturedImports(limit: 10, after: nil).items, [found])
        let bytes = try reopened.openCapturedImport(input.reference)
        XCTAssertEqual(try bytes.source.read(offset: 0, maximumByteCount: 100), source.data)
        XCTAssertEqual(bytes.content.capture, input.capture)
        let saved = try ResourceExamples.output(reopened.publishCapturedImport(input.reference))
        XCTAssertEqual(saved.metadata, input.metadata); XCTAssertEqual(saved.content.reference, input.version)
        XCTAssertEqual(try ResourceExamples.output(reopened.publishCapturedImport(input.reference)), saved)
        XCTAssertEqual(try reopened.listResources(limit: 10).items.count, 1)
        let receipt = try XCTUnwrap(reopened.resolveCapturedImport(input.reference))
        XCTAssertEqual(try ResourceExamples.output(receipt), saved)
    }
    func testRepeatedPrepareIgnoresPoisonOrDifferentNewSourceAndKeepsOriginalDigest() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let input = try CaptureExamples.input(), original = CaptureExamples.Source()
        let first = try CaptureExamples.prepared(store.prepareCapturedImport(input, bytes: original))
        let poison = CaptureExamples.Source(poison: true), different = CaptureExamples.Source("captured B")
        XCTAssertEqual(try CaptureExamples.prepared(store.prepareCapturedImport(input, bytes: poison)), first)
        XCTAssertEqual(try CaptureExamples.prepared(store.prepareCapturedImport(input, bytes: different)), first)
        XCTAssertEqual(poison.reads, 0); XCTAssertEqual(different.reads, 0)
        XCTAssertEqual(try store.openCapturedImport(input.reference).source.read(offset: 0, maximumByteCount: 100), original.data)
        let old = input.metadata
        let renamed = try ResourceMetadata(reference: old.reference, name: "other", notes: old.notes, createdAt: old.createdAt, modifiedAt: old.modifiedAt)
        let mismatch = try CapturedImportInput(reference: input.reference, metadata: renamed, version: input.version,
            filename: input.filename, mediaType: input.mediaType, capture: input.capture)
        XCTAssertEqual(try store.prepareCapturedImport(mismatch, bytes: poison), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(poison.reads, 0)
    }
}
