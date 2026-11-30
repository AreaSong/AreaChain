import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import XCTest

final class BookmarkPersistenceTests: XCTestCase {
    func testWebSyntaxIsLocalAndKeepsTheEntireAddressLiteral() throws {
        for url in ["HTTPS://例子.测试/%2f?q=例#片段", "https://%65xample.com/?x=%00", "http://[::1]:65535/", "https://example.com:080/",
                    "http://[1:2:3:4:5:6:7:8]", "http://[::ffff:192.0.2.1]", "http://[1:2:3:4:5:6:192.0.2.1]"] {
            let value = try bookmark(0, url: url)
            XCTAssertEqual(Array(value.url.utf8), Array(url.utf8))
            XCTAssertNil(value.title)
        }
        for url in ["//host/x", "http:///x", "https://@host", "https://name:secret@host", "https://h:999999999999999999999/x",
                    "https://h:-1", "https://h:abc", "https://h:", "https://h:0", "https://h:65536", "https://h/bad%2",
                    "https://%00host/", "https://%0Dhost/", "https://foo%40bar/", "https://x/white space", "javascript:x",
                    "https://host/<x>", "https://host/a[b]", "https://host/a[\u{0301}]\u{0301}", "https://foo%40%CC%81bar/",
                    "https://host/?a={x}", "https://host/#x#y", "http://[bad]/", "http://[1:2]/",
                    "http://[1:2:3:4:5:6:7::8]", "http://[::ffff:192.0.2.256]", "http://[::ffff:192.00.2.1]", "http://[fe80::1%25en0]/"] {
            XCTAssertThrowsError(try bookmark(0, url: url)) { XCTAssertEqual($0 as? BookmarkValidation, .invalidURL) }
        }
    }

    func testLiteralCreationSearchReferenceRecycleAndRestoreAcrossConnections() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let url = "https://example.test/needle?token=%2B#Keep"
        let original = try bookmark(0, url: url), duplicate = try bookmark(1, url: url)
        let creation = request(.create(original))
        _ = try first.commitBookmark(creation); _ = try first.commitBookmark(request(.create(duplicate)))
        XCTAssertEqual(try first.listBookmarks(recycled: false, limit: 1, after: nil).items, [original])
        XCTAssertThrowsError(try first.readBookmarkTarget(.name(url), recycled: false)) {
            XCTAssertEqual($0 as? TaskTargetLookupError, .ambiguousName)
        }
        let query = ContentSearchQuery(library: original.reference.object.library, text: "Needle", localeIdentifier: "en")
        let hits = try first.search(.init(query: query), cancellation: .init())
        let object = original.reference.object
        XCTAssertEqual(hits.hit(for: object)?.locations, [.url])
        XCTAssertEqual(try first.openSearchHit(hits, object: object, location: .url).bookmark, original)
        XCTAssertEqual(try first.readContentObject(.current(object), position: .object), .bookmark(original))
        XCTAssertNil(try first.readObjectDocument(object))
        XCTAssertThrowsError(try first.readContentObject(.fixed(.init(object: object, contentRevision: .fresh())), position: .object)) {
            XCTAssertEqual($0 as? DocumentObjectReadError, .versionUnavailable)
        }
        let tombstone = try output(second.commitBookmark(change(original, recycled: true)))
        XCTAssertThrowsError(try first.openSearchHit(hits, object: object, location: .url)) {
            XCTAssertEqual($0 as? ContentSearchError, .staleHit)
        }
        XCTAssertThrowsError(try first.readContentObject(.current(object), position: .object))
        let restored = try output(second.commitBookmark(change(tombstone, recycled: false)))
        let proof = BookmarkRestorationCheck(tombstone: tombstone, current: restored)
        XCTAssertEqual(try first.verifyBookmarkRestorations([proof]), [.init(check: proof, verified: true)])
        XCTAssertEqual(try first.readContentObject(.current(object), position: .object), .bookmark(restored))
        XCTAssertEqual(try first.readBookmarkResult(creation.reference)?.output, original)
        try first.close()
        let fresh = try fixture.open(); defer { try? fresh.close() }
        XCTAssertEqual(try fresh.readBookmark(object), restored)
    }

    func testNoChangeLedgerCannotConfirmAnUncommittedOrAlteredPreimage() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let original = try bookmark(0)
        _ = try store.commitBookmark(request(.create(original)))
        let noop = change(original, recycled: false)
        XCTAssertEqual(try output(store.commitBookmark(noop)), original)
        XCTAssertEqual(try store.readBookmarkResult(noop.reference)?.output, original)
        for revision in [original.reference.revision, .fresh()] {
            let fake = try BookmarkSnapshot(reference: .init(object: original.reference.object, revision: revision),
                url: "https://example.test/altered", title: nil, notes: "", createdAt: original.createdAt, modifiedAt: original.modifiedAt)
            let wrong = change(fake, recycled: false)
            let record = try BookmarkStoredResult(request: wrong, baseline: fake, output: fake, commitID: nil)
            try store.queue.write { try BookmarkRequestRecord.insert(record, in: $0) }
            XCTAssertThrowsError(try store.readBookmarkResult(wrong.reference)) {
                XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
            }
            try store.queue.write { try $0.execute(sql: "DELETE FROM requests WHERE request=?", arguments: [wrong.reference.request.rawValue.uuidString]) }
        }
        XCTAssertEqual(try store.readBookmarkResult(noop.reference)?.output, original)
    }

    private func bookmark(_ index: Int, url: String = "https://example.test/link") throws -> BookmarkSnapshot {
        let time = try DomainExamples.instant(100)
        return try .init(reference: .init(object: DomainExamples.numberedObject(index), revision: .fresh()), url: url,
            title: nil, notes: "", createdAt: time, modifiedAt: time)
    }

    private func change(_ value: BookmarkSnapshot, recycled: Bool) -> LocalBookmarkRequest {
        request(.setRecycled(.init(object: value.reference.object, expected: value.reference.revision, revision: .fresh(),
            modifiedAt: value.modifiedAt, recycled: recycled, effectiveAt: value.modifiedAt)))
    }

    private func request(_ mutation: BookmarkMutation) -> LocalBookmarkRequest {
        .init(reference: .init(library: mutation.target.library, invocation: .fresh(), request: .fresh()), mutation: mutation)
    }

    private func output(_ outcome: CommitOutcome<BookmarkSnapshot>) throws -> BookmarkSnapshot {
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt): return receipt.output
        case .noChange(let receipt): return receipt.output
        default: throw BookmarkValidation.invalidMutation
        }
    }
}
