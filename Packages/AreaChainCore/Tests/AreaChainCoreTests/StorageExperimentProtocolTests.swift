#if os(macOS)
import ApplicationCore
import CoreContracts
import Domain
import Foundation
@testable import TaskStoreProcessProbe
import XCTest

final class StorageExperimentProtocolTests: XCTestCase {
    private func request(scale: Int = 10, engine: String = "grdb", journal: String = "wal", build: String? = nil) throws -> StorageExperimentInput {
        let object: [String: Any] = ["engine": engine, "journal": journal, "build": build ?? StorageExperimentInput.Build.actual.rawValue,
                                     "scale": scale, "samples": 5, "seed": 7_341]
        return try JSONDecoder().decode(StorageExperimentInput.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testOnlyDeclaredScalesAndMatchingRealBuildAreAccepted() throws {
        for scale in [10, 100, 1_000, 10_000, 100_000] { try request(scale: scale).validate() }
        for scale in [0, 1, 999, 100_001, Int.max] {
            XCTAssertThrowsError(try request(scale: scale).validate()) { XCTAssertEqual($0 as? TaskPersistenceError, .invalidOccurrence) }
        }
        #if DEBUG
        XCTAssertEqual(StorageExperimentInput.Build.actual.rawValue, "debug")
        let wrong = "release"
        #else
        XCTAssertEqual(StorageExperimentInput.Build.actual.rawValue, "release")
        let wrong = "debug"
        #endif
        XCTAssertThrowsError(try request(build: wrong).validate()) { XCTAssertEqual($0 as? TaskPersistenceError, .invalidOccurrence) }
    }

    func testExplicitJournalRequiredAndCoreDataDeleteRejectedBeforeCreatingAnything() throws {
        try request(journal: "delete").validate()
        try request(engine: "coreData").validate()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AreaChain-RejectedProbe-\(UUID().uuidString)")
        XCTAssertThrowsError(try StorageExperiment.run(request(engine: "coreData", journal: "delete"), root: root,
                                                     library: ContractExamples.library, busyMilliseconds: 3_000)) {
            XCTAssertTrue($0 is StorageExperimentReportedFailure)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        let missing = Data("{\"engine\":\"grdb\",\"scale\":10,\"samples\":5,\"seed\":7341}".utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(StorageExperimentInput.self, from: missing))
        XCTAssertThrowsError(try request(journal: "unsupported"))
    }

    func testTwoPassCorpusHasIdenticalValuesBytesAndFingerprintAtBoundaryIndices() throws {
        var first = StorageCorpusDigest(), second = StorageCorpusDigest()
        for index in [0, 1, 9, 99, 999, 9_999, 99_999] {
            let original = try StorageExperimentCorpus.item(index, library: ContractExamples.library)
            let regenerated = try StorageExperimentCorpus.item(index, library: ContractExamples.library)
            XCTAssertEqual(original.document, regenerated.document)
            XCTAssertEqual(original.task, regenerated.task)
            XCTAssertEqual(original.occurrence, regenerated.occurrence)
            XCTAssertEqual(original.document.blocks.count, 6)
            XCTAssertEqual(original.document.relations.count, 2)
            let left = try StorageCorpusFingerprint(original), right = try StorageCorpusFingerprint(regenerated)
            XCTAssertTrue(left.matches(right)); XCTAssertEqual(left.encodedBytes, original.payloadBytes)
            first.append(left); second.append(right)
        }
        XCTAssertEqual(first.hex, second.hex)
        XCTAssertEqual(first.hex.count, 64)
        // 已提交旧生成器的 10 对象语料实测编码量；流式化不能减成空内容来换容量。
        let ten = try (0..<10).map { try StorageExperimentCorpus.item($0, library: ContractExamples.library) }
        XCTAssertEqual(ten.reduce(0) { $0 + $1.payloadBytes }, 42_597)
        XCTAssertEqual(ten.compactMap(\.task).count, 5)
        XCTAssertEqual(ten.reduce(0) { $0 + $1.document.blocks.count }, 60)
        XCTAssertEqual(ten.reduce(0) { $0 + $1.document.relations.count }, 20)
    }

    private func fingerprint(_ content: ContentBlock.Content) throws -> StorageCorpusFingerprint {
        let block = try ContentBlock(id: DocumentExamples.block(0), content: content)
        let document = try ContentDocument(owner: DocumentExamples.record, revision: ContractExamples.revision, blocks: [block])
        return try StorageCorpusFingerprint(.init(task: nil, occurrence: nil, document: document, payloadBytes: 0))
    }

    func testFingerprintPreservesUnicodeLiteralControlsAndNumericDistinctions() throws {
        let composed = try fingerprint(.paragraph("é\n\u{0}\t")), decomposed = try fingerprint(.paragraph("e\u{301}\n\u{0}\t"))
        XCTAssertNotEqual(composed.hex, decomposed.hex)
        XCTAssertTrue(try composed.matches(fingerprint(.paragraph("é\n\u{0}\t"))))
        XCTAssertNotEqual(try fingerprint(.paragraph("line\r\n")).hex, try fingerprint(.paragraph("line\n")).hex)
        XCTAssertNotEqual(try fingerprint(.heading(level: 1, text: "same")).hex, try fingerprint(.heading(level: 2, text: "same")).hex)
        XCTAssertNotEqual(try fingerprint(.listItem(marker: .numbered(1), text: "same")).hex,
                          try fingerprint(.listItem(marker: .numbered(2), text: "same")).hex)
    }

    func testFingerprintKeepsReferenceIdentityAndCurrentFixedSelectorDistinct() throws {
        let source = BodyLocation(owner: DocumentExamples.record.object, position: .block(DocumentExamples.block(0)))
        let relation = try RelationRef(id: DocumentExamples.relation(0), source: source, target: .current(ContractExamples.resource))
        let fixed = try RelationRef(id: relation.id, source: source,
            target: .fixed(.init(object: ContractExamples.resource, contentRevision: ContractExamples.revision)))
        let another = try RelationRef(id: DocumentExamples.relation(1), source: source, target: relation.target)
        let original = try fingerprint(.reference(kind: .resource, relation: relation))
        XCTAssertNotEqual(original.hex, try fingerprint(.reference(kind: .resource, relation: fixed)).hex)
        XCTAssertNotEqual(original.hex, try fingerprint(.reference(kind: .resource, relation: another)).hex)
    }
}
#endif
