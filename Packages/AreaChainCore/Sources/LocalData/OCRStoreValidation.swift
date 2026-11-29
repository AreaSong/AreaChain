import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import TaskStoreCoding

enum OCRStoreValidation {
    static func snapshot(_ row: Row, scope: LibraryScope) throws -> OCRJobSnapshot {
        let value = try OCRSnapshotCoding.snapshot(from: row["payload"])
        guard value.definition.reference.library == scope.library, row["library"] as String == scope.library.rawValue.uuidString,
              row["invocation"] as String == value.definition.reference.invocation.rawValue.uuidString,
              row["revision"] as String == value.revision.rawValue.uuidString else { throw TaskPersistenceError.corruptRecord }
        return value
    }
    static func validateSources(_ definition: OCRJobDefinition, in db: Database, scope: LibraryScope) throws {
        guard definition.reference.library == scope.library else { throw TaskPersistenceError.wrongLibrary }
        for input in definition.pages {
            let source = input.source
            guard source.object.library == scope.library, let row = try Row.fetchOne(db,
                sql: "SELECT * FROM resource_versions WHERE library=? AND object=? AND revision=?",
                arguments: [source.object.library.rawValue.uuidString, source.object.object.rawValue.uuidString,
                    source.contentRevision.rawValue.uuidString]), try ResourceStoreValidation.version(row, scope: scope).reference == source else {
                throw ResourceValidation.versionUnavailable
            }
        }
    }
    static func validateHistory(_ record: OCRRequestRecord, in db: Database, scope: LibraryScope) throws {
        let definition = record.output.definition
        guard let current = try Row.fetchOne(db, sql: "SELECT * FROM ocr_jobs WHERE library=? AND invocation=?",
            arguments: [scope.library.rawValue.uuidString, definition.reference.invocation.rawValue.uuidString]),
              try snapshot(current, scope: scope).definition == definition else { throw TaskPersistenceError.corruptRecord }
        try validateSources(definition, in: db, scope: scope)
    }
    static func allowsCapture(
        _ references: Set<CommitRequestRef>, creating objects: Set<ObjectRef>, in db: Database, scope: LibraryScope
    ) throws -> Bool {
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM ocr_jobs")
        while let row = try cursor.next() {
            for binding in try snapshot(row, scope: scope).bindings {
                let target = binding.request
                if references.contains(target.reference) { return false }
                switch target {
                case .task(let request):
                    if case .create = request.mutation, objects.contains(request.mutation.target.task) { return false }
                case .record(let request):
                    if case .create(let record) = request.mutation, objects.contains(record.metadata.reference.object) { return false }
                }
            }
        }
        return true
    }

    static func validate(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM ocr_jobs")
        while let row = try cursor.next() {
            try cancellation?.check()
            let value = try snapshot(row, scope: scope)
            for binding in value.bindings {
                let reference = binding.request.reference
                let kind = try LocalRequestLedger.recordedKind(reference, in: db)
                guard try TaskCaptureRows.kind(reference, in: db) == nil, kind != .taskRecurrence, kind != .taskRecurrenceChange,
                      kind != .taskDefinitionEdit else {
                    throw TaskPersistenceError.corruptRecord
                }
            }
            try validateSources(value.definition, in: db, scope: scope)
            let reference = try CommitRequestRef(library: scope.library, invocation: .init(validating: row["request_invocation"]),
                request: .init(validating: row["request_id"]))
            guard let record = try OCRRequestRecord.read(reference, in: db, scope: scope),
                  try OCRSnapshotCoding.encode(record.output) == OCRSnapshotCoding.encode(value) else { throw TaskPersistenceError.corruptRecord }
        }
    }
}
