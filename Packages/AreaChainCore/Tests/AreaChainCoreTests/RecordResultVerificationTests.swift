#if os(macOS)
import ApplicationCore
import CoreContracts
import Domain
import XCTest
@testable import TaskStoreProcessProbe

final class RecordResultVerificationTests: XCTestCase {
    func testProbeDocumentResultRejectsAReceiptWithTheWrongPersistedBody() throws {
        let baseline = try RecordPersistenceExamples.snapshot()
        let edit = try RecordPersistenceExamples.edit(baseline, edits: [.replaceText(DocumentExamples.block(0), "expected")])
        let request = RecordPersistenceExamples.operation(.edit(edit))
        let expected = try RecordAggregatePreparation.apply(request.mutation, current: baseline).snapshot
        let wrong = try RecordAggregateSnapshot(metadata: expected.metadata, document: baseline.document)
        let receipt = CommitReceipt(request: request.reference, commit: CommitID.fresh(), output: wrong)
        XCTAssertThrowsError(try StorageExperiment.checkedRecordDocumentResult(.committed(receipt), request: request, current: baseline)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }

    func testProbeCannotTurnAFalseNoChangeReceiptIntoExpectedChangedDocument() throws {
        let baseline = try RecordPersistenceExamples.snapshot()
        let edit = try RecordPersistenceExamples.edit(baseline, edits: [.replaceText(DocumentExamples.block(0), "expected")])
        let request = RecordPersistenceExamples.operation(.edit(edit))
        let expected = try RecordAggregatePreparation.apply(request.mutation, current: baseline).snapshot
        let falseNoChange = NoChangeReceipt(request: request.reference, output: expected)
        XCTAssertThrowsError(try StorageExperiment.checkedRecordDocumentResult(.noChange(falseNoChange), request: request, current: baseline)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        let actual = CommitReceipt(request: request.reference, commit: CommitID.fresh(), output: expected)
        guard case .changed(let result) = try StorageExperiment.checkedRecordDocumentResult(.committed(actual), request: request, current: baseline) else {
            return XCTFail("只有已核实际变更才可返回changed")
        }
        XCTAssertEqual(result.document, actual.output.document)
    }

    func testProbeVerifiesRequestIdentityAndPreservesRealNoChange() throws {
        let baseline = try RecordPersistenceExamples.snapshot()
        let request = RecordPersistenceExamples.operation(.edit(try RecordPersistenceExamples.edit(baseline)))
        let wrongRequest = RecordPersistenceExamples.request(DomainExamples.scope.library)
        let falseReceipt = NoChangeReceipt(request: wrongRequest, output: baseline)
        XCTAssertThrowsError(try StorageExperiment.checkedRecordDocumentResult(.noChange(falseReceipt), request: request, current: baseline)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
        let actual = NoChangeReceipt(request: request.reference, output: baseline)
        XCTAssertEqual(try StorageExperiment.checkedRecordDocumentResult(.noChange(actual), request: request, current: baseline),
                       .noChange(actual.output.document))
        let falseChanged = CommitReceipt(request: request.reference, commit: CommitID.fresh(), output: baseline)
        XCTAssertThrowsError(try StorageExperiment.checkedRecordDocumentResult(.committed(falseChanged), request: request, current: baseline)) {
            XCTAssertEqual($0 as? TaskPersistenceError, .corruptRecord)
        }
    }
}
#endif
