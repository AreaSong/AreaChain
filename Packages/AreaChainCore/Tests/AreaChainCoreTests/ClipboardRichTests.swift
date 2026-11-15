import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class ClipboardRichTests: XCTestCase {
    func testPrepareAcceptPublishReopenAndLaterEditNeverChangesOriginalProposal() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open()
        let proposal = try richProposal(store)
        XCTAssertEqual(try store.prepareClipboardRich(proposal), .prepared(try .init(proposal: proposal)))
        XCTAssertEqual(try store.publishClipboardRich(proposal.reference), .rejected(.invalidInput))
        XCTAssertEqual(try store.commitRecord(proposal.request), .rejected(.requestIdentityMismatch))
        _ = try store.acceptClipboardRich(.init(proposal: proposal, lossIDs: []))
        let created = try RecordPersistenceExamples.output(store.publishClipboardRich(proposal.reference))
        XCTAssertEqual(created, proposal.record)
        let block = created.document.blocks[1]
        let edit = try RecordPersistenceExamples.edit(created, edits: [.replaceText(block.id, "later literal edit")])
        _ = try RecordPersistenceExamples.output(store.commitRecord(.init(
            reference: RecordPersistenceExamples.request(proposal.reference.library), mutation: .edit(edit))))
        try store.close()
        let reopened = try fixture.open(); defer { try? reopened.close() }
        XCTAssertEqual(try reopened.listClipboardRich(limit: 10).items.first?.proposal, proposal)
        XCTAssertEqual(try RecordPersistenceExamples.output(reopened.publishClipboardRich(proposal.reference)), created)
        XCTAssertEqual(try reopened.readRecord(proposal.record.metadata.reference.object)?.document.blocks[1].content,
            .paragraph("later literal edit"))
        XCTAssertEqual(try reopened.listRecords(limit: 10).items.count, 1)
    }
    func testLossesRequireExactSelectionAndBlockedResultsCannotBeAccepted() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let issue = ClipboardRichIssue(id: "html.inline.0", kind: .inlineFormatting, detail: "strong")
        let proposal = try richProposal(store, issues: [issue])
        _ = try store.prepareClipboardRich(proposal)
        XCTAssertThrowsError(try ClipboardRichAcceptance(proposal: proposal, lossIDs: []))
        XCTAssertThrowsError(try ClipboardRichAcceptance(proposal: proposal, lossIDs: ["html.inline.other"]))
        XCTAssertEqual(try store.publishClipboardRich(proposal.reference), .rejected(.invalidInput))
        _ = try store.acceptClipboardRich(.init(proposal: proposal, lossIDs: [issue.id]))
        _ = try RecordPersistenceExamples.output(store.publishClipboardRich(proposal.reference))
        let blocked = try richProposal(store, index: 1, issues: [.init(id: "rtf.unknown.0", kind: .unknownFeature, detail: "object")])
        _ = try store.prepareClipboardRich(blocked)
        XCTAssertThrowsError(try ClipboardRichAcceptance(proposal: blocked, lossIDs: []))
        XCTAssertEqual(try store.publishClipboardRich(blocked.reference), .rejected(.invalidInput))
        XCTAssertEqual(try store.listRecords(limit: 10).items.count, 1)
    }
    func testLossMachineIDsRejectUnicodeEquivalenceInsteadOfNormalizingConsent() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        for bad in ["\u{00e9}", "e\u{0301}", "loss with space", "loss,comma"] {
            XCTAssertThrowsError(try ClipboardRichResult(converterID: "fixture", converterVersion: "1", encoding: "utf8", blocks: [],
                issues: [.init(id: bad, kind: .inlineFormatting, detail: "user detail 中文")]))
        }
        let proposal = try richProposal(store, issues: [.init(id: "K0", kind: .layout, detail: "layout")])
        XCTAssertTrue(Set(["K0"]) == Set(["\u{212a}0"]))
        XCTAssertThrowsError(try ClipboardRichAcceptance(proposal: proposal, lossIDs: ["\u{212a}0"]))
        XCTAssertNoThrow(try ClipboardRichAcceptance(proposal: proposal, lossIDs: ["K0"]))
    }
    func testCanonicalCrossTableReservationsAreRejectedOnReadAndReopenWithoutChangingFiles() throws {
        for pair in 0..<3 {
            let fixture = try TaskStoreExamples(), store = try fixture.open(), proposal = try richProposal(store)
            let object = proposal.record.metadata.reference.object, library = object.library
            let text = "independent plain body", data = Data(text.utf8), now = try DomainExamples.instant(20)
            let plain = try ClipboardRecordInput(observation: .init(id: UUID(), capturedAt: now,
                representation: "public.utf8-plain-text", byteCount: data.count,
                digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()), sourceBytes: data,
                request: .init(reference: RecordPersistenceExamples.request(library), mutation: .create(.init(
                    metadata: RecordPersistenceExamples.metadata(object), document: .init(owner: proposal.record.document.owner,
                        revision: .fresh(), blocks: [ContentBlock(id: .fresh(), content: .paragraph(text))])))))
            if pair < 2 { _ = try store.prepareClipboardRich(proposal) }
            else { _ = try store.prepareClipboardRecord(plain) }
            let connection = try DatabaseQueue(path: fixture.url.path)
            try connection.write { db in
                if pair == 0 { try ClipboardRecordJournal(input: plain).insert(in: db) }
                else {
                    let base = try CaptureExamples.input()
                    let capture = try CapturedImportInput(reference: base.reference,
                        metadata: .init(reference: .init(object: object, revision: .fresh()), name: "Canonical capture", createdAt: now, modifiedAt: now),
                        version: .init(object: object, contentRevision: .fresh()), filename: base.filename, mediaType: base.mediaType, capture: base.capture)
                    let content = try ResourceContentVersion(reference: capture.version, filename: capture.filename,
                        mediaType: capture.mediaType, byteCount: 8, digest: String(repeating: "a", count: 64), capture: capture.capture)
                    try ResourceOutputJournalRecord(input: .capture(capture), content: content).insert(in: db)
                }
            }
            XCTAssertThrowsError(try store.listResources(limit: 10)) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            try connection.close(); try store.close()
            let before = try CandidateFileBytes(fixture.url)
            XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            XCTAssertEqual(try CandidateFileBytes(fixture.url), before)
        }
    }
    func testExactSchemaTenMainWALAndManagedResourceBytesAreRejectedWithoutMigrationOrMutation() throws {
        let fixture = try TaskStoreExamples()
        var configuration = Configuration(); configuration.journalMode = .wal
        let legacy = try DatabaseQueue(path: fixture.url.path, configuration: configuration); defer { try? legacy.close() }
        let bytes = Data("own schema10 resource bytes".utf8), object = DomainExamples.numberedObject(93_000), time = try DomainExamples.instant(20)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let content = try ResourceContentVersion(reference: .init(object: object, contentRevision: .fresh()), filename: "original.bin",
            mediaType: "application/octet-stream", byteCount: bytes.count, digest: digest)
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: "Original schema10", createdAt: time, modifiedAt: time)
        let snapshot = try ResourceSnapshot(metadata: metadata, content: content)
        let request = try LocalResourceRequest(reference: RecordPersistenceExamples.request(object.library), mutation: .create(snapshot))
        try legacy.write { db in
            for sql in LegacyRichSchema.version10 { try db.execute(sql: sql) }
            try db.execute(sql: "PRAGMA user_version=10")
            try db.execute(sql: "INSERT INTO store_scope(library,format) VALUES (?,10)", arguments: [object.library.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO objects(library,object,kind) VALUES (?,?,'resource')",
                arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString])
            try db.execute(sql: "INSERT INTO resources(library,object,revision,current_revision,created_at,payload) VALUES (?,?,?,?,?,?)",
                arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString, metadata.reference.revision.rawValue.uuidString,
                    content.reference.contentRevision.rawValue.uuidString, time.value.timeIntervalSinceReferenceDate,
                    try ResourceSnapshotCoding.encode(metadata)])
            try db.execute(sql: "INSERT INTO resource_versions(library,object,revision,digest,byte_count,payload) VALUES (?,?,?,?,?,?)",
                arguments: [object.library.rawValue.uuidString, object.object.rawValue.uuidString, content.reference.contentRevision.rawValue.uuidString,
                    digest, bytes.count, try ResourceSnapshotCoding.encode(content)])
            try db.execute(sql: "INSERT INTO requests(library,invocation,request,kind,input,baseline,output,commit_id) VALUES (?,?,?,'resource',?,NULL,?,?)",
                arguments: [object.library.rawValue.uuidString, request.reference.invocation.rawValue.uuidString, request.reference.request.rawValue.uuidString,
                    try ResourceSnapshotCoding.encode(request), try ResourceSnapshotCoding.encode(snapshot), UUID().uuidString])
        }
        let byteRoot = ResourceExamples.bytesRoot(fixture)
        try FileManager.default.createDirectory(at: byteRoot, withIntermediateDirectories: false)
        let original = ResourceExamples.blob(fixture, content); try bytes.write(to: original)
        let before = try CandidateFileBytes(fixture.url)
        XCTAssertGreaterThan(try XCTUnwrap(before.wal).count, 0)
        let schemaBefore = try legacy.read { try String.fetchAll($0, sql: "SELECT sql FROM sqlite_master WHERE type='table' ORDER BY name") }
        XCTAssertThrowsError(try fixture.open()) { XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore) }
        XCTAssertEqual(try CandidateFileBytes(fixture.url), before); XCTAssertEqual(try Data(contentsOf: original), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: byteRoot.path), [original.lastPathComponent])
        let schemaAfter = try legacy.read { try String.fetchAll($0, sql: "SELECT sql FROM sqlite_master WHERE type='table' ORDER BY name") }
        XCTAssertEqual(schemaAfter, schemaBefore)
        XCTAssertEqual(try legacy.read { try Int.fetchOne($0, sql: "PRAGMA user_version") }, 10)
    }
    private func richProposal(_ store: TemporaryTaskStore, index: Int = 0, issues: [ClipboardRichIssue] = []) throws -> ClipboardRichProposal {
        let library = DomainExamples.scope.library, sourceObject = DomainExamples.numberedObject(91_000 + index)
        let data = Data("<h1>Title</h1><p>中文 literal</p>".utf8), now = try DomainExamples.instant(10)
        let sourceRef = RecordPersistenceExamples.request(library)
        let observation = try ClipboardObservation(id: UUID(), capturedAt: now, representation: "public.html", byteCount: data.count,
            digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        let input = try ClipboardRetentionInput(reference: sourceRef, observation: observation,
            metadata: .init(reference: .init(object: sourceObject, revision: .fresh()), name: "Original", createdAt: now, modifiedAt: now),
            version: .init(object: sourceObject, contentRevision: .fresh()), filename: "source.html", mediaType: "text/html")
        _ = try store.prepareClipboardRetention(input, bytes: RichBytes(data))
        let source = try ResourceExamples.output(store.publishClipboardRetention(sourceRef)).content
        let object = DomainExamples.numberedObject(92_000 + index), owner = DocumentOwner(object: object, kind: .record)
        let blocks = [try ContentBlock(id: .fresh(), content: .heading(level: 1, text: "Title")),
                      try ContentBlock(id: .fresh(), content: .paragraph("中文 literal"))]
        let result = try ClipboardRichResult(converterID: "synthetic.manual", converterVersion: "1", encoding: "utf8", blocks: blocks, issues: issues)
        let sourceID = BodyBlockID.fresh()
        let relation = try RelationRef(id: .fresh(), source: .init(owner: object, position: .block(sourceID)), target: .fixed(source.reference))
        let reference = try ContentBlock(id: sourceID, content: .reference(kind: .resource, relation: relation))
        let record = try RecordAggregateSnapshot(metadata: RecordPersistenceExamples.metadata(object),
            document: .init(owner: owner, revision: .fresh(), blocks: blocks + [reference]))
        return try .init(observation: observation, source: source, result: result,
            request: .init(reference: RecordPersistenceExamples.request(library), mutation: .create(record)))
    }
}
private struct RichBytes: ResourceByteSource {
    let data: Data
    init(_ data: Data) { self.data = data }
    var byteCount: Int { data.count }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        data.subdata(in: offset..<min(offset + maximumByteCount, data.count))
    }
}
