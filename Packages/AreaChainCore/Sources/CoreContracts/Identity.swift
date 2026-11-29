import Foundation

/// 标签只区分身份用途；同一 UUID 不能让资料库、对象和调用互相代用。
public struct Identity<Tag>: Hashable, Sendable {
    public let rawValue: UUID

    public init(rawValue: UUID) {
        self.rawValue = rawValue
    }

    /// 不修剪输入，避免把错误定位参数悄悄解释成另一个合法请求。
    public init(validating value: String) throws {
        guard value.utf8.count == 36, let uuid = UUID(uuidString: value) else {
            throw ContractViolation.invalidIdentity
        }
        self.rawValue = uuid
    }

    public static func fresh() -> Self {
        Self(rawValue: UUID())
    }
}

public enum IdentityTag {
    public enum Library {}
    public enum Object {}
    public enum ObjectRevision {}
    public enum ContentRevision {}
    public enum Occurrence {}
    public enum RecurrenceTrack {}
    public enum RecurrenceRuleRevision {}
    public enum Relation {}
    public enum Invocation {}
    public enum CommitRequest {}
    public enum Commit {}
    public enum BodyBlock {}
    public enum TableRow {}
    public enum TableColumn {}
}

public typealias LibraryID = Identity<IdentityTag.Library>
public typealias ObjectID = Identity<IdentityTag.Object>
public typealias ObjectRevision = Identity<IdentityTag.ObjectRevision>
public typealias ContentRevision = Identity<IdentityTag.ContentRevision>
public typealias OccurrenceID = Identity<IdentityTag.Occurrence>
public typealias RecurrenceTrackID = Identity<IdentityTag.RecurrenceTrack>
public typealias RecurrenceRuleRevision = Identity<IdentityTag.RecurrenceRuleRevision>
public typealias RelationID = Identity<IdentityTag.Relation>
public typealias InvocationID = Identity<IdentityTag.Invocation>
public typealias CommitRequestID = Identity<IdentityTag.CommitRequest>
public typealias CommitID = Identity<IdentityTag.Commit>
public typealias BodyBlockID = Identity<IdentityTag.BodyBlock>
public typealias TableRowID = Identity<IdentityTag.TableRow>
public typealias TableColumnID = Identity<IdentityTag.TableColumn>
