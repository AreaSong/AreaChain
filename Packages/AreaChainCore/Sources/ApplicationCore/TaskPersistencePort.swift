import CoreContracts
import Domain

public enum TaskPersistenceError: Error, Equatable, Sendable {
    case invalidLocation, unsupportedStore, wrongLibrary, missingObject, duplicateIdentity, staleRevision
    case invalidOccurrence, corruptRecord, busy, unavailable
}

/// 候选仓储的本地数据库边界，不提供授权、耐久请求去重、传播或系统效果保证。
public protocol TaskPersistencePort: Sendable {
    func createTask(_ definition: TaskDefinition, occurrence: TaskOccurrence) throws
    func readDefinition(_ reference: ObjectRef) throws -> TaskDefinition?
    func readOccurrence(_ reference: OccurrenceRef) throws -> TaskOccurrence?
    func updateDefinition(_ replacement: TaskDefinition, expectedRevision: ObjectRevision) throws
    func applyOccurrence(_ reference: OccurrenceRef, command: OccurrenceCommand,
                         context: OccurrenceEditContext, fact: OccurrenceFactInput) throws -> OccurrenceMutation
}
