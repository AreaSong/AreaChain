import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation
import GRDB
import LocalData
import XCTest

final class ImageEditConcurrencyTests: XCTestCase {
    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [(Int, ImageEditPreparation?)] = []
        func add(_ index: Int, _ value: ImageEditPreparation?) { lock.lock(); values.append((index, value)); lock.unlock() }
        func read() -> [(Int, ImageEditPreparation?)] { lock.lock(); defer { lock.unlock() }; return values }
    }
    private final class BarrierSource: ResourceByteSource, @unchecked Sendable {
        let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        let data: Data
        private let lock = NSLock()
        private var paused = false
        var byteCount: Int { data.count }
        init(_ text: String) { data = Data(text.utf8) }
        func read(offset: Int, maximumByteCount: Int) throws -> Data {
            lock.lock(); let pause = !paused; paused = true; lock.unlock()
            if pause {
                entered.signal()
                guard resume.wait(timeout: .now() + 10) == .success else { throw ResourceValidation.invalidVersion }
            }
            guard offset >= 0, offset <= data.count, maximumByteCount > 0 else { throw ResourceValidation.invalidVersion }
            return data.subdata(in: offset..<(offset + min(maximumByteCount, data.count - offset)))
        }
    }
    func testTwoConnectionsCompetingForOneOutputVersionHaveOneHeaderWinner() throws {
        let fixture = try TaskStoreExamples(), first = try fixture.open(), second = try fixture.open()
        defer { try? first.close(); try? second.close() }
        let source = try ImageEditExamples.source(first), a = try ImageEditExamples.input(source)
        let b = try ImageEditPreparationInput(reference: RecordPersistenceExamples.request(DomainExamples.scope.library), definition: a.definition,
            encoding: a.encoding, target: a.target, filename: a.filename, renderEvidence: a.renderEvidence)
        let left = BarrierSource("output A"), right = BarrierSource("output B"), results = Results(), done = DispatchGroup()
        for (index, store, input, bytes) in [(0, first, a, left), (1, second, b, right)] {
            done.enter()
            DispatchQueue.global().async {
                defer { done.leave() }
                do { results.add(index, try store.prepareImageEdit(input, bytes: bytes)) } catch { results.add(index, nil) }
            }
        }
        var finished = false
        defer { left.resume.signal(); right.resume.signal(); if !finished { _ = done.wait(timeout: .now() + 10) } }
        XCTAssertEqual(left.entered.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(right.entered.wait(timeout: .now() + 10), .success)
        left.resume.signal(); right.resume.signal()
        XCTAssertEqual(done.wait(timeout: .now() + 10), .success); finished = true
        let observed = results.read()
        XCTAssertEqual(observed.count, 2); XCTAssertTrue(observed.allSatisfy { $0.1 != nil })
        let winners = observed.compactMap { pair -> (Int, ImageEditSnapshot)? in
            if case .some(.prepared(let value)) = pair.1 { return (pair.0, value) }; return nil
        }
        let refused = observed.filter { $0.1 == .rejected(.requestIdentityMismatch) }
        XCTAssertEqual(winners.count, 1); XCTAssertEqual(refused.count, 1)
        let winner = try XCTUnwrap(winners.first)
        let bytes = try first.openImageEditOutput(winner.1.reference)
        XCTAssertEqual(try bytes.source.read(offset: 0, maximumByteCount: 100), winner.0 == 0 ? left.data : right.data)
        XCTAssertEqual(try first.listImageEdits(limit: 10).items.count, 1)
        let saved = try ResourceExamples.output(first.publishImageEdit(winner.1.reference))
        XCTAssertEqual(saved.content.reference, a.target.version)
        XCTAssertEqual(try first.listResources(limit: 10).items.count, 2)
    }
    func testImagePrepareCommitBusyIsIndeterminateAndDoesNotInventADurableJournal() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope, busyTimeout: 0.01, journal: .rollbackDelete)
        let source = try ImageEditExamples.source(store), input = try ImageEditExamples.input(source), encoded = ImageEditExamples.Source()
        let reader = try DatabaseQueue(path: fixture.url.path), entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { done.signal() }
            _ = try? reader.read { db in
                _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM resource_outputs"); entered.signal()
                guard release.wait(timeout: .now() + 10) == .success else { throw TaskPersistenceError.unavailable }
            }
        }
        var finished = false
        defer { release.signal(); if !finished { _ = done.wait(timeout: .now() + 10) }; try? reader.close(); try? store.close() }
        XCTAssertEqual(entered.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(try store.prepareImageEdit(input, bytes: encoded), .indeterminate(input.reference))
        XCTAssertNil(try store.readImageEdit(input.reference)); XCTAssertNil(try store.resolveImageEdit(input.reference))
        release.signal(); XCTAssertEqual(done.wait(timeout: .now() + 10), .success); finished = true
        let prepared = try ImageEditExamples.prepared(store.prepareImageEdit(input, bytes: encoded))
        XCTAssertEqual(prepared.input, input)
        XCTAssertEqual(try ResourceExamples.output(store.publishImageEdit(input.reference)).content.reference, input.target.version)
    }
}
