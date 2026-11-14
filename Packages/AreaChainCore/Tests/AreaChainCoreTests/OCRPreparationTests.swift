import ApplicationCore
import CoreContracts
import Domain
import Foundation
import XCTest

final class OCRPreparationTests: XCTestCase {
    func testEmptySuccessAndPageFailurePreserveEarlierResultsUntilExplicitResume() throws {
        let definition = try OCRExamples.definition(), initial = try OCRExamples.create(definition)
        let first = try OCRExamples.edit(initial, .recordPage(ordinal: 0, result: OCRExamples.result(definition, ordinal: 0, state: .noText)))
        XCTAssertEqual(first.pages[0].text, ""); XCTAssertFalse(first.isStopped); XCTAssertEqual(first.nextOrdinal, 1)
        let failure = try OCRExamples.result(definition, ordinal: 1, state: .failed(.recognitionFailed))
        let stopped = try OCRExamples.edit(first, .recordPage(ordinal: 1, result: failure))
        XCTAssertTrue(stopped.isStopped); XCTAssertEqual(stopped.pages[0], first.pages[0])
        XCTAssertThrowsError(try OCRExamples.edit(stopped, .recordPage(ordinal: 2, result: OCRExamples.result(definition, ordinal: 2))))
        let resumed = try OCRExamples.edit(stopped, .resume)
        let retried = try OCRExamples.edit(resumed, .recordPage(ordinal: 1, result: OCRExamples.result(definition, ordinal: 1)))
        XCTAssertEqual(retried.pages[1].attempts.count, 2); XCTAssertEqual(retried.pages[1].attempts[0], failure)
        let complete = try OCRExamples.edit(retried, .recordPage(ordinal: 2, result: OCRExamples.result(definition, ordinal: 2)))
        XCTAssertTrue(complete.isComplete); XCTAssertNil(complete.nextOrdinal)
        XCTAssertEqual(complete.pages.map(\.input.source), definition.pages.map(\.source))
    }
    func testOutOfOrderWrongPageConfigurationAndDuplicateReceiptAreRejected() throws {
        let definition = try OCRExamples.definition(), current = try OCRExamples.create(definition)
        XCTAssertThrowsError(try OCRExamples.edit(current, .recordPage(ordinal: 1, result: OCRExamples.result(definition, ordinal: 1))))
        XCTAssertThrowsError(try OCRExamples.edit(current, .recordPage(ordinal: 0, result: OCRExamples.result(definition, ordinal: 1))))
        let result = try OCRExamples.result(definition, ordinal: 0)
        let changedConfiguration = try OCRPageResult(input: result.input, configuration: OCRExamples.configuration(languages: ["en-US"]),
            attempt: UUID(), state: result.state, observations: result.observations)
        XCTAssertThrowsError(try OCRExamples.edit(current, .recordPage(ordinal: 0, result: changedConfiguration)))
        let first = try OCRExamples.edit(current, .recordPage(ordinal: 0, result: result))
        XCTAssertThrowsError(try OCRExamples.edit(first, .recordPage(ordinal: 0, result: result)))
        let duplicate = try OCRPageResult(input: definition.pages[1], configuration: definition.configuration,
            attempt: result.attempt, state: .noText, observations: [])
        XCTAssertThrowsError(try OCRExamples.edit(first, .recordPage(ordinal: 1, result: duplicate)))
    }
    func testHumanEditsPreserveOriginalObservationsAndExactUTF8() throws {
        let definition = try OCRExamples.definition(pages: 1), initial = try OCRExamples.create(definition)
        let raw = try OCRExamples.result(definition, ordinal: 0, text: "original")
        let recognized = try OCRExamples.edit(initial, .recordPage(ordinal: 0, result: raw))
        let revised = try OCRExamples.edit(recognized, .revisePage(ordinal: 0, text: "é"))
        XCTAssertEqual(revised.pages[0].attempts, [raw]); XCTAssertEqual(revised.pages[0].text, "é")
        let literal = try OCRExamples.edit(revised, .revisePage(ordinal: 0, text: "e\u{301}"))
        XCTAssertNotEqual(literal, revised)
        XCTAssertTrue(try XCTUnwrap(literal.pages[0].editedText).utf8.elementsEqual("e\u{301}".utf8))
        let same = OCRJobMutation(reference: definition.reference, expectedRevision: literal.revision, newRevision: .fresh(),
            edit: .revisePage(ordinal: 0, text: "e\u{301}"))
        XCTAssertFalse(try OCRPreparation.apply(.edit(same), current: literal).changed)
        XCTAssertThrowsError(try OCRPreparation.apply(.edit(.init(reference: definition.reference,
            expectedRevision: revised.revision, newRevision: .fresh(), edit: .resume)), current: literal))
    }
    func testBindingFreezesACompleteOriginalTargetRequestWithoutExecutingIt() throws {
        let definition = try OCRExamples.definition(pages: 1), initial = try OCRExamples.create(definition)
        let completed = try OCRExamples.edit(initial, .recordPage(ordinal: 0, result: OCRExamples.result(definition, ordinal: 0)))
        let target = try RecordPersistenceExamples.operation(.create(RecordPersistenceExamples.snapshot()))
        XCTAssertThrowsError(try OCRExamples.edit(initial, .bindTarget(.record(target))))
        let bound = try OCRExamples.edit(completed, .bindTarget(.record(target)))
        XCTAssertEqual(bound.bindings, [.init(sourceRevision: completed.revision, request: .record(target))])
        let edited = try OCRExamples.edit(bound, .revisePage(ordinal: 0, text: "new input"))
        XCTAssertEqual(edited.bindings, bound.bindings)
        let second = try RecordPersistenceExamples.operation(.create(RecordPersistenceExamples.snapshot(1)))
        let reused = try OCRExamples.edit(edited, .bindTarget(.record(second)))
        XCTAssertEqual(reused.bindings.count, 2); XCTAssertEqual(reused.bindings.last?.sourceRevision, edited.revision)
        XCTAssertEqual(reused.bindings.first, bound.bindings.first)
    }
    func testInvalidPageGeometryObservationAndEmptyFailureCannotMasqueradeAsSuccess() throws {
        let definition = try OCRExamples.definition(pages: 1)
        XCTAssertThrowsError(try OCRInputPage(source: definition.pages[0].source, page: 0))
        XCTAssertThrowsError(try OCRNormalizedRect(x: .nan, y: 0, width: 1, height: 1))
        XCTAssertThrowsError(try OCRTextObservation(text: "x", confidence: 1.1))
        XCTAssertThrowsError(try OCRPageResult(input: definition.pages[0], configuration: definition.configuration,
            attempt: UUID(), state: .recognized, observations: []))
        XCTAssertThrowsError(try OCRPageResult(input: definition.pages[0], configuration: definition.configuration,
            attempt: UUID(), state: .noText, observations: [.init(text: "not empty")]))
    }
}
