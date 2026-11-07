import CoreContracts
import Foundation

public struct TaskDefinition: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case oneTime, repeating }
    public enum Availability: Hashable, Sendable { case active, paused, ended }

    public let reference: ObjectRevisionRef
    public let title: String
    public let kind: Kind
    public let availability: Availability
    public let allowsSkipping: Bool

    /// 此处保存定义快照，不生成重复规则，也不以当前模板改写既有执行。
    public init(reference: ObjectRevisionRef, title: String, kind: Kind,
                availability: Availability = .active, allowsSkipping: Bool = false) throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DomainValidation.blankTitle
        }
        self.reference = reference
        self.title = title
        self.kind = kind
        self.availability = availability
        self.allowsSkipping = allowsSkipping
    }
}
