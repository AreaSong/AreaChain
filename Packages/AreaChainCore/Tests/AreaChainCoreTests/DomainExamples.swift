import CoreContracts
import Domain
import Foundation

enum DomainExamples {
    static let taskRevision = ObjectRevision(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000101"))
    static let initialRevision = ObjectRevision(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000102"))
    static let changedRevision = ObjectRevision(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000103"))
    static let nextRevision = ObjectRevision(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000104"))
    static let occurrenceID = OccurrenceID(rawValue: ContractExamples.uuid("00000000-0000-4000-8000-000000000105"))
    static let childTask = ContractExamples.object("00000000-0000-4000-8000-000000000106")

    static func definition(object: ObjectRef = ContractExamples.task, kind: TaskDefinition.Kind = .oneTime,
                           allowsSkipping: Bool = false) throws -> TaskDefinition {
        try TaskDefinition(reference: .init(object: object, revision: taskRevision),
                           title: "事项原文", kind: kind, allowsSkipping: allowsSkipping)
    }

    static func occurrence(object: ObjectRef = ContractExamples.task, kind: TaskDefinition.Kind = .oneTime,
                           allowsSkipping: Bool = false) throws -> TaskOccurrence {
        try TaskOccurrence(definition: definition(object: object, kind: kind, allowsSkipping: allowsSkipping),
                           id: occurrenceID, revision: initialRevision)
    }

    static func instant(_ seconds: Double) throws -> Instant {
        try Instant(Date(timeIntervalSince1970: seconds))
    }

    static func fact(_ seconds: Double, unknown: Bool = false) throws -> OccurrenceFactInput {
        let time = try instant(seconds)
        return OccurrenceFactInput(occurredAt: unknown ? .unknown : .known(time), recordedAt: time,
                                   source: unknown ? .imported : .user)
    }

    static func edit(from old: ObjectRevision = initialRevision,
                     to new: ObjectRevision = changedRevision) -> OccurrenceEditContext {
        OccurrenceEditContext(expectedRevision: old, newRevision: new)
    }
}
