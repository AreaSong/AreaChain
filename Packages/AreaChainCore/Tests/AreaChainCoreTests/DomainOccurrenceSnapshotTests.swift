import CoreContracts
import Domain
import XCTest

final class DomainOccurrenceSnapshotTests: XCTestCase {
    private func snapshot(_ state: OccurrenceState, commands: [OccurrenceCommand], allowsSkipping: Bool = true) throws -> OccurrenceSnapshot {
        let original = try DomainExamples.occurrence(allowsSkipping: allowsSkipping)
        return try OccurrenceSnapshot(reference: original.reference, definitionRevision: original.definitionRevision,
            allowsSkipping: allowsSkipping, revision: DomainExamples.nextRevision, timing: original.timing, state: state,
            facts: commands.map { .init(command: $0, time: try DomainExamples.fact(100, unknown: true)) })
    }

    func testEverySupportedStateAndReopenedHistoryRestoresExactValues() throws {
        let cases: [(OccurrenceState, [OccurrenceCommand])] = [(.pending, []), (.inProgress, [.start]),
            (.completed, [.start, .complete]), (.cancelled, [.cancel]), (.skipped, [.skip]),
            (.pending, [.complete, .reopen]), (.completed, [.skip, .reopen, .complete])]
        for (state, commands) in cases {
            let stored = try snapshot(state, commands: commands)
            let restored = try TaskOccurrence(restoring: stored)
            XCTAssertEqual(restored.snapshot, stored)
            XCTAssertEqual(restored.state, state)
            XCTAssertEqual(restored.facts.map(\.command), commands)
            XCTAssertEqual(restored.revision, DomainExamples.nextRevision)
            XCTAssertTrue(restored.facts.allSatisfy { $0.time.occurredAt == .unknown })
        }
    }

    func testInvalidMiddleTransitionIsRejectedEvenWithMatchingFinalFact() throws {
        let stored = try snapshot(.completed, commands: [.complete, .start, .complete])
        XCTAssertThrowsError(try TaskOccurrence(restoring: stored)) {
            XCTAssertEqual($0 as? OccurrenceSnapshotValidation, .invalidHistory(1))
        }
    }

    func testRedundantFactsAndStateMismatchAreRejected() throws {
        XCTAssertThrowsError(try TaskOccurrence(restoring: snapshot(.completed, commands: [.complete, .complete]))) {
            XCTAssertEqual($0 as? OccurrenceSnapshotValidation, .redundantFact(1))
        }
        XCTAssertThrowsError(try TaskOccurrence(restoring: snapshot(.pending, commands: [.complete]))) {
            XCTAssertEqual($0 as? OccurrenceSnapshotValidation, .stateFactMismatch)
        }
    }

    func testEmptyHistoryAndSkippingEligibilityAreChecked() throws {
        for state in [OccurrenceState.inProgress, .completed, .skipped, .cancelled] {
            XCTAssertThrowsError(try TaskOccurrence(restoring: snapshot(state, commands: []))) {
                XCTAssertEqual($0 as? OccurrenceSnapshotValidation, .missingStateFact)
            }
        }
        XCTAssertThrowsError(try TaskOccurrence(restoring: snapshot(.pending, commands: [.skip, .reopen], allowsSkipping: false))) {
            XCTAssertEqual($0 as? OccurrenceSnapshotValidation, .skippingNotAllowed)
        }
    }

    func testDifferentDefinitionReferenceCannotRestoreAnOccurrence() throws {
        let original = try DomainExamples.occurrence()
        let stored = OccurrenceSnapshot(reference: original.reference,
            definitionRevision: .init(object: DomainExamples.childTask, revision: DomainExamples.taskRevision),
            allowsSkipping: false, revision: original.revision, timing: original.timing, state: .pending, facts: [])
        XCTAssertThrowsError(try TaskOccurrence(restoring: stored)) {
            XCTAssertEqual($0 as? OccurrenceSnapshotValidation, .referenceMismatch)
        }
    }

    func testRecordedAndOccurredTimesArePreservedWithoutOrderingAssumptions() throws {
        let original = try DomainExamples.occurrence()
        let facts: [OccurrenceSnapshot.Fact] = [try .init(command: .complete, time: DomainExamples.fact(500)),
                                               try .init(command: .reopen, time: DomainExamples.fact(100, unknown: true))]
        let stored = OccurrenceSnapshot(reference: original.reference, definitionRevision: original.definitionRevision,
            allowsSkipping: false, revision: DomainExamples.nextRevision, timing: original.timing, state: .pending, facts: facts)
        let restored = try TaskOccurrence(restoring: stored)
        XCTAssertEqual(restored.facts[0].time.recordedAt, try DomainExamples.instant(500))
        XCTAssertEqual(restored.facts[1].time.recordedAt, try DomainExamples.instant(100))
        XCTAssertEqual(restored.facts[1].time.occurredAt, .unknown)
    }
}
