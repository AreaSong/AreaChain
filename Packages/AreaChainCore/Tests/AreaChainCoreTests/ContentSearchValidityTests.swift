import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
@testable import LocalData
import TaskStoreCoding
import XCTest

final class ContentSearchValidityTests: XCTestCase {
    func testExplicitUnicodeCaseAndWidthMatchingProfileAndLiteralCursorBinding() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let value = try ContentSearchExamples.record(store, title: "中文 CAFÉ ＡＢＣ Straße", blocks: [
            DocumentExamples.paragraph(0, "e\u{301}clair plain / | quoted")])
        for query in ["中文", "cafe", "ａｂｃ", "STRASSE", "éclair", "e\u{301}clair", "/ |"] {
            XCTAssertEqual(try ContentSearchExamples.search(store, query).hit(for: value.metadata.reference.object)?.kind, .record, query)
        }
        XCTAssertEqual(try ContentSearchExamples.search(store, "abc").knownCount, 0)
        let cases = [("CAFÉ", "cafe"), ("e\u{301}clair", "éclair"), ("ＡＢＣ", "abc"), ("Straße", "STRASSE"), ("中文", "中文")]
        for (text, query) in cases {
            XCTAssertEqual(ContentSearchMatching.contains(text, query: .init(library: DomainExamples.scope.library,
                text: query, localeIdentifier: Locale.current.identifier)), text.localizedStandardContains(query), "\(text) / \(query)")
        }
        XCTAssertTrue(ContentSearchMatching.contains("I", query: .init(library: DomainExamples.scope.library, text: "ı", localeIdentifier: "tr_TR")))
        XCTAssertFalse(ContentSearchMatching.contains("I", query: ContentSearchExamples.query("ı")))
        let snapshot = try ContentSearchExamples.search(store, "éclair")
        XCTAssertThrowsError(try snapshot.page(query: ContentSearchExamples.query("e\u{301}clair"), limit: 10)) {
            XCTAssertEqual($0 as? ContentSearchError, .queryMismatch)
        }
    }

    func testBudgetAndCancellationAreNeverCompleteEmptyResults() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        _ = try ContentSearchExamples.task(store)
        _ = try ContentSearchExamples.record(store)
        XCTAssertEqual(try ContentSearchExamples.search(store, budget: .init(maxObjects: 0)).status, .partial(.objectBudget))
        XCTAssertEqual(try ContentSearchExamples.search(store, budget: .init(maxObjects: 1)).status, .partial(.objectBudget))
        let matches = try ContentSearchExamples.search(store, budget: .init(maxMatches: 1))
        XCTAssertEqual(matches.status, .partial(.matchBudget))
        XCTAssertEqual(matches.knownCount, 1)
        XCTAssertEqual(try ContentSearchExamples.search(store, "absent").status, .complete)
        let token = ContentSearchCancellation(); token.cancel()
        let cancelled = try store.search(.init(query: ContentSearchExamples.query()), cancellation: token)
        XCTAssertEqual(cancelled.status, .cancelled)
        XCTAssertEqual(cancelled.knownCount, 0)
        XCTAssertThrowsError(try ContentSearchExamples.search(store, " \n"))
        XCTAssertThrowsError(try ContentSearchExamples.search(store, budget: .init(maxObjects: -1)))
    }

    func testOpenRejectsMetadataBodyAndPositionChangesRatherThanChoosingANeighbour() throws {
        for edits in [[], [.replaceText(DocumentExamples.block(0), "changed")], [.remove(DocumentExamples.block(0))]] as [[DocumentEdit]] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let value = try ContentSearchExamples.record(store, blocks: [DocumentExamples.paragraph(0, "needle text"), ContentSearchExamples.table()])
            let snapshot = try ContentSearchExamples.search(store)
            let location = ContentSearchLocation.body(.init(owner: value.metadata.reference.object, position: .block(DocumentExamples.block(0))))
            let changed = try RecordPersistenceExamples.edit(value, title: edits.isEmpty ? "renamed" : value.metadata.title, edits: edits)
            _ = try store.commitRecord(RecordPersistenceExamples.operation(.edit(changed)))
            XCTAssertThrowsError(try store.openSearchHit(snapshot, object: value.metadata.reference.object, location: location)) {
                XCTAssertEqual($0 as? ContentSearchError, .staleHit)
            }
        }
    }

    func testWrongScopeUnknownObjectAndNonHitPositionDoNotFallBack() throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let value = try ContentSearchExamples.record(store)
        let snapshot = try ContentSearchExamples.search(store)
        XCTAssertThrowsError(try store.search(.init(query: .init(library: .fresh(), text: "needle")), cancellation: .init())) {
            XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary)
        }
        XCTAssertThrowsError(try snapshot.page(query: .init(library: .fresh(), text: "needle"), limit: 10)) {
            XCTAssertEqual($0 as? ContentSearchError, .queryMismatch)
        }
        XCTAssertThrowsError(try store.openSearchHit(snapshot, object: DomainExamples.numberedObject(99), location: .title)) {
            XCTAssertEqual($0 as? ContentSearchError, .unknownHit)
        }
        XCTAssertThrowsError(try store.openSearchHit(snapshot, object: value.metadata.reference.object,
            location: .body(.init(owner: value.metadata.reference.object, position: .block(DocumentExamples.block(99)))))) {
            XCTAssertEqual($0 as? ContentSearchError, .invalidLocation)
        }
    }

    func testDamagedNonMatchingRowAndPrivateMetadataCannotBecomeAnEmptySuccess() throws {
        for privateValue in [false, true] {
            let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
            let value = try ContentSearchExamples.record(store, title: "not matching")
            if privateValue {
                let old = value.metadata
                let metadata = RecordMetadata(reference: old.reference, title: old.title, day: old.day,
                    createdAt: old.createdAt, modifiedAt: old.modifiedAt, protection: .private)
                try store.queue.write { try $0.execute(sql: "UPDATE records SET payload=?", arguments: [RecordSnapshotCoding.encode(metadata)]) }
            } else { try fixture.sql("UPDATE documents SET payload=x'0001'") }
            XCTAssertThrowsError(try ContentSearchExamples.search(store, "absent", budget: .init(maxObjects: 0))) {
                if privateValue { XCTAssertEqual($0 as? RecordValidation, .unsupportedProtection) }
                else { XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord) }
            }
        }
    }
}
