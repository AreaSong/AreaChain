import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation
import XCTest

final class PersistenceContractTests: XCTestCase {
    func testSameUnicodeAllTimingAndPrecisionAcrossCloseReopen() throws {
        let values = try PersistenceContractExamples.timingValues()
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let store = try PersistenceContractExamples.open(engine, at: fixture.root)
            for value in values {
                try store.port.createTask(PersistenceContractExamples.definition(object: value.reference.task), occurrence: value)
            }
            try store.close()
            let reopened = try PersistenceContractExamples.open(engine, at: fixture.root)
            defer { try? reopened.close() }
            for value in values {
                XCTAssertEqual(try reopened.port.readOccurrence(value.reference), value)
                XCTAssertEqual(try reopened.port.readDefinition(value.reference.task)?.title, " 中文🙂\nLiteral /task complete | > // ")
            }
            XCTAssertEqual(try reopened.port.readOccurrence(values[2].reference)?.timing.reminders[0].value.timeIntervalSinceReferenceDate,
                           0.000000123456)
        }
    }

    func testSameDuplicateScopeMissingAndStaleInputRejections() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let store = try PersistenceContractExamples.open(engine, at: fixture.root)
            defer { try? store.close() }
            let definition = try DomainExamples.definition()
            let original = try DomainExamples.occurrence()
            try store.port.createTask(definition, occurrence: original)
            XCTAssertThrowsError(try store.port.createTask(definition, occurrence: original)) {
                XCTAssertEqual($0 as? TaskPersistenceError, .duplicateIdentity)
            }
            let foreign = ObjectRef(library: ContractExamples.otherLibrary, object: original.reference.task.object)
            XCTAssertThrowsError(try store.port.readDefinition(foreign)) { XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary) }
            let missing = try DomainExamples.occurrence(object: DomainExamples.childTask).reference
            XCTAssertNil(try store.port.readOccurrence(missing))
            XCTAssertThrowsError(try store.port.applyOccurrence(missing, command: .complete,
                context: DomainExamples.edit(), fact: DomainExamples.fact(1))) { XCTAssertEqual($0 as? TaskPersistenceError, .missingObject) }
            XCTAssertThrowsError(try store.port.applyOccurrence(original.reference, command: .complete,
                context: DomainExamples.edit(from: DomainExamples.taskRevision), fact: DomainExamples.fact(1))) {
                XCTAssertEqual($0 as? TaskPersistenceError, .staleRevision)
            }
            XCTAssertThrowsError(try store.port.applyOccurrence(original.reference, command: .complete,
                context: DomainExamples.edit(to: original.revision), fact: DomainExamples.fact(1))) {
                XCTAssertEqual($0 as? DomainValidation, .unchangedRevision)
            }
            XCTAssertEqual(try store.port.readOccurrence(original.reference), original)
        }
    }

    func testSameNoChangeAndDefinitionUpdatePreserveOccurrenceFactsAndBasis() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let store = try PersistenceContractExamples.open(engine, at: fixture.root)
            defer { try? store.close() }
            let definition = try DomainExamples.definition(allowsSkipping: true)
            let original = try DomainExamples.occurrence(allowsSkipping: true)
            try store.port.createTask(definition, occurrence: original)
            let completed = try store.port.applyOccurrence(original.reference, command: .complete,
                context: DomainExamples.edit(), fact: DomainExamples.fact(200)).occurrence
            XCTAssertEqual(try store.port.applyOccurrence(original.reference, command: .complete,
                context: DomainExamples.edit(from: DomainExamples.changedRevision, to: DomainExamples.nextRevision),
                fact: DomainExamples.fact(900)), .noChange(completed))
            let replacement = try TaskDefinition(reference: .init(object: original.reference.task, revision: DomainExamples.changedRevision),
                title: "新模板", kind: .repeating, availability: .paused)
            try store.port.updateDefinition(replacement, expectedRevision: DomainExamples.taskRevision)
            XCTAssertEqual(try store.port.readDefinition(original.reference.task), replacement)
            XCTAssertEqual(try store.port.readOccurrence(original.reference), completed)
            XCTAssertEqual(completed.definitionRevision, definition.reference)
            XCTAssertEqual(completed.facts[0].time.recordedAt, try DomainExamples.instant(200))
        }
    }

    func testSameCASExpectationOnIndependentConnectionsOrCoordinators() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let first = try PersistenceContractExamples.open(engine, at: fixture.root)
            let definition = try DomainExamples.definition()
            let original = try DomainExamples.occurrence()
            try first.port.createTask(definition, occurrence: original)
            let second = try PersistenceContractExamples.open(engine, at: fixture.root)
            defer { try? first.close(); try? second.close() }
            let attempts = PersistenceAttempts()
            let fact = try DomainExamples.fact(500)
            DispatchQueue.concurrentPerform(iterations: 2) { index in
                do {
                    attempts.append(.success(try (index == 0 ? first.port : second.port).applyOccurrence(original.reference,
                        command: index == 0 ? .complete : .cancel, context: DomainExamples.edit(), fact: fact)))
                } catch { attempts.append(.failure(error as? TaskPersistenceError ?? .unavailable)) }
            }
            let result = attempts.values()
            XCTAssertEqual(result.compactMap { try? $0.get() }.count, 1)
            XCTAssertEqual(result.filter { if case .failure(.staleRevision) = $0 { return true }; return false }.count, 1)
            let saved = try XCTUnwrap(first.port.readOccurrence(original.reference))
            XCTAssertEqual(saved.facts.count, 1)
            XCTAssertTrue([OccurrenceState.completed, .cancelled].contains(saved.state))
            XCTAssertEqual(try second.port.readOccurrence(original.reference), saved)
        }
    }

    func testSameWrongLibraryAndOtherEngineFilesAreNotRebound() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let store = try PersistenceContractExamples.open(engine, at: fixture.root)
            let original = try DomainExamples.occurrence()
            try store.port.createTask(DomainExamples.definition(), occurrence: original)
            try store.close()
            let evidence = try engine == .grdb ? GRDBContractEvidence(url: fixture.url) : nil
            defer { try? evidence?.close() }
            let logicalBefore = try evidence?.state()
            let before = try Data(contentsOf: fixture.url)
            XCTAssertThrowsError(try PersistenceContractExamples.open(engine, at: fixture.root,
                scope: .init(library: ContractExamples.otherLibrary))) { XCTAssertEqual($0 as? TaskPersistenceError, .wrongLibrary) }
            XCTAssertThrowsError(try PersistenceContractExamples.open(engine == .grdb ? .coreData : .grdb, at: fixture.root)) {
                XCTAssertEqual($0 as? TaskPersistenceError, .unsupportedStore)
            }
            XCTAssertEqual(try evidence?.state(), logicalBefore)
            XCTAssertEqual(try Data(contentsOf: fixture.url), before)
            let reopened = try PersistenceContractExamples.open(engine, at: fixture.root)
            defer { try? reopened.close() }
            XCTAssertEqual(try reopened.port.readOccurrence(original.reference), original)
        }
    }

    func testSameClosedStoreRejectsAccessWithoutImplicitReopening() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let store = try PersistenceContractExamples.open(engine, at: fixture.root)
            try store.port.createTask(DomainExamples.definition(), occurrence: DomainExamples.occurrence())
            try store.close()
            XCTAssertThrowsError(try store.port.readDefinition(ContractExamples.task)) { XCTAssertEqual($0 as? TaskPersistenceError, .unavailable) }
        }
    }

    func testSameLifecycleAndClosedReopenContractOnBothEngines() throws {
        for engine in PersistenceEngine.allCases {
            let fixture = try TaskStoreExamples()
            let store = try PersistenceContractExamples.open(engine, at: fixture.root)
            let definition = try DomainExamples.definition(allowsSkipping: true)
            let original = try DomainExamples.occurrence(allowsSkipping: true)
            try store.port.createTask(definition, occurrence: original)
            XCTAssertEqual(try store.port.readDefinition(original.reference.task), definition)
            XCTAssertEqual(try store.port.readOccurrence(original.reference), original)
            let completed = try store.port.applyOccurrence(original.reference, command: .complete,
                context: DomainExamples.edit(), fact: DomainExamples.fact(500, unknown: true)).occurrence
            XCTAssertEqual(completed.state, .completed)
            XCTAssertEqual(completed.facts.map(\.command), [.complete])
            try store.close()
            let reopened = try PersistenceContractExamples.open(engine, at: fixture.root)
            defer { try? reopened.close() }
            XCTAssertEqual(try reopened.port.readOccurrence(original.reference), completed)
            let result = try reopened.port.applyOccurrence(original.reference, command: .reopen,
                context: DomainExamples.edit(from: DomainExamples.changedRevision, to: DomainExamples.nextRevision), fact: DomainExamples.fact(700))
            XCTAssertEqual(result.occurrence.state, .pending)
            XCTAssertEqual(result.occurrence.facts.map(\.command), [.complete, .reopen])
            XCTAssertEqual(result.occurrence.facts[0].time.occurredAt, .unknown)
        }
    }
}
