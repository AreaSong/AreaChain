/// 保存生成该次机会的不可变规则依据。保存一行本身不使它免于未来规则修改。
public struct TaskOccurrenceRecurrence: Hashable, Sendable {
    public let origin: DerivedTaskRecurrenceSlot
    package let application: Int
    public let manuallyAdjusted: Bool
    public let explicitlyFixed: Bool

    package init(origin: DerivedTaskRecurrenceSlot, application: Int, manuallyAdjusted: Bool = false, explicitlyFixed: Bool = false) {
        self.origin = origin
        self.application = application
        self.manuallyAdjusted = manuallyAdjusted
        self.explicitlyFixed = explicitlyFixed
    }
}

extension TaskOccurrence {
    public var isProtectedFromRecurrenceChanges: Bool {
        guard let recurrence else { return false }
        return recurrence.manuallyAdjusted || recurrence.explicitlyFixed || !facts.isEmpty
    }

    package func fixingRecurrence(context: OccurrenceEditContext) throws -> OccurrenceMutation {
        guard let recurrence, !isProtectedFromRecurrenceChanges else { throw TaskRecurrenceValidation.invalidSlot }
        try validate(context, changing: true)
        var value = self
        value.recurrence = .init(origin: recurrence.origin, application: recurrence.application, explicitlyFixed: true)
        value.revision = context.newRevision
        return .changed(value)
    }
}
