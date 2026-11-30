import ApplicationCore
import CoreContracts
import Domain
import GRDB
import TaskStoreCoding

/// 保留同库子请求身份，追加内容本身仍只在原 OCR 绑定和共有内容请求中。
struct OCRTaskDescriptionClaim {
    static let table = "ocr_task_description_targets"
    static let schema = """
        CREATE TABLE ocr_task_description_targets (
            library TEXT NOT NULL, invocation TEXT NOT NULL, request TEXT NOT NULL, job TEXT NOT NULL,
            parent_invocation TEXT NOT NULL, parent_request TEXT NOT NULL,
            source_invocation TEXT NOT NULL, source_request TEXT NOT NULL,
            PRIMARY KEY(library, invocation, request), UNIQUE(library, parent_invocation, parent_request),
            FOREIGN KEY(library, job) REFERENCES ocr_jobs(library, invocation),
            FOREIGN KEY(library, parent_invocation, parent_request) REFERENCES requests(library, invocation, request),
            FOREIGN KEY(library, source_invocation, source_request) REFERENCES requests(library, invocation, request))
        """

    let reference: CommitRequestRef
    let parent: CommitRequestRef
    let source: CommitRequestRef
    let job: OCRJobRef

    static func read(_ ref: CommitRequestRef, in db: Database) throws -> Self? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT job,parent_invocation,parent_request,source_invocation,source_request FROM ocr_task_description_targets
            WHERE library=? AND invocation=? AND request=?
            """, arguments: [ref.library.rawValue.uuidString, ref.invocation.rawValue.uuidString, ref.request.rawValue.uuidString]) else { return nil }
        let parent = try CommitRequestRef(library: ref.library, invocation: .init(validating: row["parent_invocation"]),
            request: .init(validating: row["parent_request"]))
        let source = try CommitRequestRef(library: ref.library, invocation: .init(validating: row["source_invocation"]),
            request: .init(validating: row["source_request"]))
        let job = try OCRJobRef(library: ref.library, invocation: .init(validating: row["job"]))
        return .init(reference: ref, parent: parent, source: source, job: job)
    }

    static func source(of job: OCRJobRef, in db: Database) throws -> CommitRequestRef {
        guard let row = try Row.fetchOne(db, sql: "SELECT request_invocation,request_id FROM ocr_jobs WHERE library=? AND invocation=?",
            arguments: [job.library.rawValue.uuidString, job.invocation.rawValue.uuidString]) else { throw OCRValidation.invalidTarget }
        return try .init(library: job.library, invocation: .init(validating: row["request_invocation"]),
            request: .init(validating: row["request_id"]))
    }

    static func insert(_ reference: CommitRequestRef, parent: LocalOCRRequest, source: CommitRequestRef, in db: Database) throws {
        try db.execute(sql: """
            INSERT INTO ocr_task_description_targets(library,invocation,request,job,parent_invocation,parent_request,source_invocation,source_request)
            VALUES (?,?,?,?,?,?,?,?)
            """, arguments: [reference.library.rawValue.uuidString, reference.invocation.rawValue.uuidString,
                reference.request.rawValue.uuidString, parent.mutation.job.invocation.rawValue.uuidString,
                parent.reference.invocation.rawValue.uuidString, parent.reference.request.rawValue.uuidString,
                source.invocation.rawValue.uuidString, source.request.rawValue.uuidString])
    }

    func binding(in db: Database, scope: LibraryScope) throws -> OCRTargetBinding {
        guard let parent = try OCRRequestRecord.read(parent, in: db, scope: scope), parent.commitID != nil,
              let baseline = parent.baseline, let previous = try OCRRequestRecord.read(source, in: db, scope: scope), previous.commitID != nil,
              try OCRSnapshotCoding.encode(previous.output) == OCRSnapshotCoding.encode(baseline),
              case .edit(let edit) = parent.request.mutation, edit.reference == job,
              case .bindTarget(.taskDescription(let append)) = edit.edit, append.reference == reference,
              !baseline.bindings.contains(where: { $0.request.reference == reference }),
              let binding = parent.output.bindings.last, binding.sourceRevision == baseline.revision,
              binding.request == .taskDescription(append) else { throw TaskPersistenceError.corruptRecord }
        try append.validate(against: baseline)
        return binding
    }

    func authorize(in db: Database, scope: LibraryScope) throws -> TaskDefinitionRequest {
        guard case .taskDescription(let append) = try binding(in: db, scope: scope).request else {
            throw TaskPersistenceError.corruptRecord
        }
        return append.request
    }

    static func validateInitialTarget(_ append: OCRTaskDescriptionAppend, in db: Database) throws {
        let target = append.target
        let keys: StatementArguments = [target.library.rawValue.uuidString, target.object.rawValue.uuidString]
        guard let row = try Row.fetchOne(db, sql: """
            SELECT t.revision,t.payload,t.recycled,d.payload AS description FROM tasks t
            JOIN documents d ON d.library=t.library AND d.object=t.object AND d.kind='taskDescription'
            WHERE t.library=? AND t.object=?
            """, arguments: keys) else { throw OCRValidation.invalidTarget }
        let definition = try TaskStoreRowValidation.definition(row, reference: target)
        let document = try TaskSnapshotCoding.document(from: row["description"])
        guard definition.kind == .repeating, !definition.isRecycled else { throw OCRValidation.invalidTarget }
        guard definition.reference == append.request.edit.expected,
              document.revision == append.request.edit.documentContext.expectedRevision else { throw OCRValidation.staleRevision }
        let content = try TaskDefinitionContent(definition: definition, document: document)
        do { _ = try content.applying(append.request.edit) } catch { throw OCRValidation.invalidTarget }
    }
}
