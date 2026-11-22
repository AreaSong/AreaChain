import CoreContracts
import Domain

/// 已保存请求的完整事实值；构造值不提交、不授予访问，也不代替存储端耐久性保证。
public struct CollectionStoredResult: Equatable, Sendable {
    public let request: LocalCollectionRequest
    public let baseline: ManualCollectionSnapshot?
    public let output: ManualCollectionSnapshot
    public let commitID: CommitID?
    public var outcome: CommitOutcome<ManualCollectionSnapshot> {
        if let commitID { return .alreadyCommitted(.init(request: request.reference, commit: commitID, output: output)) }
        return .noChange(.init(request: request.reference, output: output))
    }
    public init(request: LocalCollectionRequest, baseline: ManualCollectionSnapshot?, output: ManualCollectionSnapshot,
                commitID: CommitID?) throws {
        let target = request.mutation.target
        guard request.reference.library == target.library, output.reference.object == target,
              baseline == nil || baseline?.reference.object == target else { throw CollectionValidation.invalidMutation }
        let expected = try CollectionPreparation.apply(request.mutation, current: baseline)
        guard expected.snapshot == output, expected.changed == (commitID != nil) else { throw CollectionValidation.invalidMutation }
        self.request = request; self.baseline = baseline; self.output = output; self.commitID = commitID
    }
}
