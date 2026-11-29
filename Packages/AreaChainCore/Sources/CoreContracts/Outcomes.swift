public enum ContractViolation: Error, Equatable, Sendable {
    case invalidIdentity
    case libraryMismatch(expected: LibraryID, actual: LibraryID)
}

/// 回执是传递事实的值；构造它不执行提交，也不证明结果已经耐久保存。
public struct CommitReceipt<Output: Equatable & Sendable>: Equatable, Sendable {
    public let request: CommitRequestRef
    public let commit: CommitID
    public let output: Output

    public init(request: CommitRequestRef, commit: CommitID, output: Output) {
        self.request = request
        self.commit = commit
        self.output = output
    }
}

/// 无变化结果不携带业务提交身份，避免将结果记录误报成业务变更。
public struct NoChangeReceipt<Output: Equatable & Sendable>: Equatable, Sendable {
    public let request: CommitRequestRef
    public let output: Output

    public init(request: CommitRequestRef, output: Output) {
        self.request = request
        self.output = output
    }
}

public enum CommitRejection: String, Equatable, Sendable {
    case invalidInput
    case scopeMismatch
    case expectedStateMismatch
    case referenceUnavailable
    case requestIdentityMismatch
    case unavailable
}

/// 本类型不实现去重、重试或恢复；未知结果必须保留原请求以供后续核对。
public enum CommitOutcome<Output: Equatable & Sendable>: Equatable, Sendable {
    case committed(CommitReceipt<Output>)
    case alreadyCommitted(CommitReceipt<Output>)
    case noChange(NoChangeReceipt<Output>)
    case rejected(CommitRejection)
    case indeterminate(CommitRequestRef)
}
