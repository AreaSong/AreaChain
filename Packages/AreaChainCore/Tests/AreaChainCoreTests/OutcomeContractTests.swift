import CoreContracts
import XCTest

final class OutcomeContractTests: XCTestCase {
    func testRequestScopeIncludesLibraryAndInvocation() {
        let original = ContractExamples.request
        let otherLibrary = CommitRequestRef(library: ContractExamples.otherLibrary,
            invocation: original.invocation, request: original.request)
        let otherInvocation = CommitRequestRef(library: original.library,
            invocation: .fresh(), request: original.request)
        XCTAssertNotEqual(original, otherLibrary)
        XCTAssertNotEqual(original, otherInvocation)
    }

    func testCommittedAndAlreadyCommittedDescribeTheSameReceiptWithDifferentDisposition() {
        let receipt = CommitReceipt(request: ContractExamples.request,
            commit: ContractExamples.commit, output: ContractExamples.note)
        let first = CommitOutcome.committed(receipt)
        let repeated = CommitOutcome.alreadyCommitted(receipt)
        XCTAssertNotEqual(first, repeated)
        guard case .alreadyCommitted(let returned) = repeated else {
            return XCTFail("重放描述必须保留 alreadyCommitted 分支")
        }
        XCTAssertEqual(returned.request, ContractExamples.request)
        XCTAssertEqual(returned.commit.rawValue,
                       ContractExamples.uuid("00000000-0000-4000-8000-000000000032"))
        XCTAssertEqual(returned.output, ContractExamples.note)
    }

    func testNoChangeValueCanBeReemittedWithoutBecomingACommit() {
        let original = NoChangeReceipt(request: ContractExamples.request, output: "v5")
        let first = CommitOutcome.noChange(original)
        // 这里只核对值的可重传语义；没有创建存储或再次应用业务意图。
        let repeated = CommitOutcome.noChange(original)
        let committed = CommitOutcome.committed(CommitReceipt(request: ContractExamples.request,
            commit: ContractExamples.commit, output: "v5"))
        XCTAssertEqual(first, repeated)
        XCTAssertNotEqual(repeated, committed)
        guard case .noChange(let receipt) = repeated else {
            return XCTFail("无变化结果不能冒充业务已提交")
        }
        XCTAssertEqual(receipt.request, ContractExamples.request)
        XCTAssertEqual(receipt.output, "v5")
    }

    func testOutputLiteralContentIsNotTrimmedOrNormalized() {
        let literal = "  第一行\n第二行\t "
        let receipt = NoChangeReceipt(request: ContractExamples.request, output: literal)
        XCTAssertEqual(Array(receipt.output.utf8), Array(literal.utf8))
    }

    func testUnknownAndRejectedOutcomesAreNotSuccessValues() {
        let unknown = CommitOutcome<String>.indeterminate(ContractExamples.request)
        let mismatch = CommitOutcome<String>.rejected(.requestIdentityMismatch)
        XCTAssertNotEqual(unknown, mismatch)
        guard case .indeterminate(let request) = unknown else {
            return XCTFail("未知结果必须保留待核对请求")
        }
        XCTAssertEqual(request, ContractExamples.request)
        XCTAssertEqual(mismatch, .rejected(.requestIdentityMismatch))
    }
}
