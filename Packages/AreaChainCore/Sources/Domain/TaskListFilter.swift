import CoreContracts

public struct TaskListFilter: Equatable, Sendable {
    public enum Tags: Equatable, Sendable {
        case any, untagged, direct(ObjectRef)
    }

    public enum Priority: String, CaseIterable, Sendable {
        case all, highPriorityOnly, p1, p2, p3, p4
    }

    public enum Reminders: String, CaseIterable, Sendable {
        case all, set, unset
    }

    public var tags: Tags
    public var priority: Priority
    public var reminders: Reminders

    public init(tags: Tags = .any, priority: Priority = .all, reminders: Reminders = .all) {
        self.tags = tags
        self.priority = priority
        self.reminders = reminders
    }

    public var isActive: Bool { self != Self() }

    public func matches(_ definition: TaskDefinition, hasSavedReminders: Bool) -> Bool {
        let matchesPriority: Bool = switch priority {
        case .all: true
        case .highPriorityOnly: definition.priority != .unmarked
        case .p1, .p2, .p3, .p4: definition.priority.rawValue == priority.rawValue
        }
        return matchesPriority && (reminders == .all || (reminders == .set) == hasSavedReminders)
    }
}
