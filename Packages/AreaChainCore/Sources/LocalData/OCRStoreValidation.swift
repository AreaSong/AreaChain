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
    static func requireActiveSources(_ definition: OCRJobDefinition, in db: Database, scope: LibraryScope) throws {
        let sources = Set(definition.pages.map { ResourceLifecycleWitness(object: $0.source.object, revision: $0.sourceLifecycleRevision) })
        for witness in sources { try ResourceStoreValidation.requireActive(witness, in: db, scope: scope) }
    }

    static func requireActiveSources(forTarget request: CommitRequestRef, in db: Database, scope: LibraryScope) throws {
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM ocr_jobs WHERE library=?",
            arguments: [scope.library.rawValue.uuidString])
        while let row = try cursor.next() {
            let job = try snapshot(row, scope: scope)
            if job.bindings.contains(where: { $0.request.reference == request }) {
                try requireActiveSources(job.definition, in: db, scope: scope)
            }
        }
    }

    static func validateHistory(_ record: OCRRequestRecord, in db: Database, scope: LibraryScope) throws {
        let definition = record.output.definition
        guard let current = try Row.fetchOne(db, sql: "SELECT * FROM ocr_jobs WHERE library=? AND invocation=?",
            arguments: [scope.library.rawValue.uuidString, definition.reference.invocation.rawValue.uuidString]),
              try snapshot(current, scope: scope).definition == definition else { throw TaskPersistenceError.corruptRecord }
        try validateSources(definition, in: db, scope: scope)
        if case .edit(let edit) = record.request.mutation, case .bindTarget(.taskDescription(let append)) = edit.edit {
            guard let claim = try OCRTaskDescriptionClaim.read(append.reference, in: db),
                  claim.parent == record.request.reference, claim.job == definition.reference,
                  let saved = try snapshot(current, scope: scope).bindings.first(where: { $0.request.reference == append.reference }),
                  try claim.binding(in: db, scope: scope) == saved else { throw TaskPersistenceError.corruptRecord }
        }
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
                case .taskDescription: break
                }
            }
        }
        return true
    }

    static func validate(_ db: Database, scope: LibraryScope, cancellation: ContentSearchCancellation?) throws {
        var descriptions = Set<CommitRequestRef>()
        let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM ocr_jobs")
        while let row = try cursor.next() {
            try cancellation?.check()
            let value = try snapshot(row, scope: scope)
            for binding in value.bindings {
                try validateBinding(binding, job: value.definition.reference, descriptions: &descriptions, in: db, scope: scope)
            }
            try validateSources(value.definition, in: db, scope: scope)
            let reference = try CommitRequestRef(library: scope.library, invocation: .init(validating: row["request_invocation"]),
                request: .init(validating: row["request_id"]))
            guard let record = try OCRRequestRecord.read(reference, in: db, scope: scope),
                  try OCRSnapshotCoding.encode(record.output) == OCRSnapshotCoding.encode(value) else { throw TaskPersistenceError.corruptRecord }
        }
        guard try Int.fetchOne(db, sql: "SELECT count(*) FROM ocr_task_description_targets") == descriptions.count else {
            throw TaskPersistenceError.corruptRecord
        }
    }

    private static func validateBinding(_ binding: OCRTargetBinding, job: OCRJobRef, descriptions: inout Set<CommitRequestRef>,
                                        in db: Database, scope: LibraryScope) throws {
        let reference = binding.request.reference
        let kind = try LocalRequestLedger.recordedKind(reference, in: db)
        guard try TaskCaptureRows.kind(reference, in: db) == nil else { throw TaskPersistenceError.corruptRecord }
        let claim = try OCRTaskDescriptionClaim.read(reference, in: db)
        if case .taskDescription = binding.request {
            guard let claim, claim.job == job, descriptions.insert(reference).inserted,
                  kind == nil || kind == .ocrTaskDescription,
                  try !LocalRequestLedger.hasOtherPreparedReservation(reference, in: db),
                  try claim.binding(in: db, scope: scope) == binding else { throw TaskPersistenceError.corruptRecord }
        } else {
            guard claim == nil, kind != .taskRecurrence, kind != .taskRecurrenceChange,
                  kind != .taskDefinitionEdit, kind != .ocrTaskDescription, kind != .taskGroup,
                  kind != .taskGroupHistory, kind != .taskParent, kind != .taskParentHistory else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }
}
