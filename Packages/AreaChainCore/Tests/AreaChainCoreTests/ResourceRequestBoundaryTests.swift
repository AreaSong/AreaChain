import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

final class ResourceRequestBoundaryTests: XCTestCase {
    func testUnstagedDescriptorAndSymlinkedAssociationAreNotAcceptedAsPublishedBytes() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let (request, original) = try ResourceExamples.stage(store)
        let unprepared = LocalResourceRequest(reference: RecordPersistenceExamples.request(DomainExamples.scope.library), mutation: .create(original))
        XCTAssertThrowsError(try store.commitResource(unprepared)) { XCTAssertEqual($0 as? ResourceValidation, .invalidVersion) }
        XCTAssertNil(try store.resolveResource(unprepared.reference))
        let name = "stage-" + request.reference.invocation.rawValue.uuidString + "-" + request.reference.request.rawValue.uuidString
        let association = ResourceExamples.bytesRoot(fixture).appendingPathComponent(name)
        let other = fixture.root.appendingPathComponent("same-stage-bytes")
        try FileManager.default.copyItem(at: association, to: other)
        try FileManager.default.removeItem(at: association)
        try FileManager.default.createSymbolicLink(at: association, withDestinationURL: other)
        XCTAssertThrowsError(try store.commitResource(request)) { XCTAssertEqual($0 as? ResourceValidation, .invalidLocation) }
        XCTAssertNil(try store.readResource(original.metadata.reference.object))
    }

    func testLiteralUTF8RequestBindingAndReplayDoNotReexecuteAfterLaterChanges() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let (initial, value) = try ResourceExamples.stage(store), old = value.metadata
        let composed = try ResourceMetadata(reference: old.reference, name: "é", notes: old.notes, createdAt: old.createdAt, modifiedAt: old.modifiedAt)
        let original = try ResourceSnapshot(metadata: composed, content: value.content)
        let request = LocalResourceRequest(reference: initial.reference, mutation: .create(original))
        _ = try store.commitResource(request)
        let equivalent = try ResourceMetadata(reference: old.reference, name: "e\u{301}", notes: old.notes,
            createdAt: old.createdAt, modifiedAt: old.modifiedAt)
        XCTAssertNotEqual(equivalent, composed)
        XCTAssertEqual(try store.commitResource(.init(reference: initial.reference,
            mutation: .create(.init(metadata: equivalent, content: value.content)))), .rejected(.requestIdentityMismatch))
        let replacement = try ResourceMetadata(reference: .init(object: old.reference.object, revision: .fresh()), name: "later",
            notes: old.notes, createdAt: old.createdAt, modifiedAt: DomainExamples.instant(20))
        let edit = LocalResourceRequest(reference: RecordPersistenceExamples.request(DomainExamples.scope.library),
            mutation: .edit(.init(metadata: replacement, expectedRevision: old.reference.revision, content: value.content)))
        let changed = try ResourceExamples.output(store.commitResource(edit))
        XCTAssertEqual(try ResourceExamples.output(store.commitResource(request)), original)
        XCTAssertEqual(try store.readResource(old.reference.object), changed)
    }

    func testBothOtherKindsRejectResourceCommitAndResolveInsteadOfReturningNil() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let (resource, _) = try ResourceExamples.stage(store)
        _ = try store.commit(TaskAggregateExamples.request(.create(TaskAggregateExamples.snapshot()), reference: resource.reference))
        XCTAssertEqual(try store.resolveResource(resource.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.commitResource(resource), .rejected(.requestIdentityMismatch))
        let (second, _) = try ResourceExamples.stage(store, index: 1)
        _ = try store.commitRecord(RecordPersistenceExamples.operation(.create(RecordPersistenceExamples.snapshot()), reference: second.reference))
        XCTAssertEqual(try store.resolveResource(second.reference), .rejected(.requestIdentityMismatch))
        XCTAssertEqual(try store.commitResource(second), .rejected(.requestIdentityMismatch))
    }
}
