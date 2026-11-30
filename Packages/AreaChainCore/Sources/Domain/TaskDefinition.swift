import CoreContracts
import Foundation

public enum TaskPriority: String, CaseIterable, Hashable, Sendable {
    case importantAndUrgent = "p1"
    case important = "p2"
    case urgent = "p3"
    case unmarked = "p4"

    public init(isImportant: Bool, isUrgent: Bool) {
        switch (isImportant, isUrgent) {
        case (true, true): self = .importantAndUrgent
        case (true, false): self = .important
        case (false, true): self = .urgent
        case (false, false): self = .unmarked
        }
    }

    public var isImportant: Bool { self == .important || self == .importantAndUrgent }
    public var isUrgent: Bool { self == .urgent || self == .importantAndUrgent }
}

public struct TaskDefinition: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case oneTime, repeating }
    public enum Availability: Hashable, Sendable { case active, paused, ended }

    public struct Lifecycle: Hashable, Sendable {
        public let revision: ObjectRevision
        public let isRecycled: Bool
        public let effectiveAt: Instant

        package init(revision: ObjectRevision, isRecycled: Bool, effectiveAt: Instant) {
            self.revision = revision
            self.isRecycled = isRecycled
            self.effectiveAt = effectiveAt
        }
    }

    public let lifecycle: Lifecycle?
    public var isRecycled: Bool { lifecycle?.isRecycled == true }

    public let reference: ObjectRevisionRef
    public let title: String
    public let kind: Kind
    public let availability: Availability
    public let allowsSkipping: Bool
    public let priority: TaskPriority

    /// 此处保存定义快照，不生成重复规则，也不以当前模板改写既有执行。
    public init(reference: ObjectRevisionRef, title: String, kind: Kind,
                availability: Availability = .active, allowsSkipping: Bool = false, priority: TaskPriority = .unmarked) throws {
        try self.init(reference: reference, title: title, kind: kind, availability: availability,
            allowsSkipping: allowsSkipping, priority: priority, lifecycle: nil)
    }

    package init(reference: ObjectRevisionRef, title: String, kind: Kind, availability: Availability,
                 allowsSkipping: Bool, priority: TaskPriority, lifecycle: Lifecycle?) throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DomainValidation.blankTitle
        }
        self.reference = reference
        self.title = title
        self.kind = kind
        self.availability = availability
        self.allowsSkipping = allowsSkipping
        self.priority = priority
        self.lifecycle = lifecycle
    }
}
