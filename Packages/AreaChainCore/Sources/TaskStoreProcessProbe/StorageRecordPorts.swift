#if os(macOS)
import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct ExperimentRecordProposal {
    let revision: ObjectRevision
    let modifiedAt: Instant
    let request: CommitRequestRef
}

extension ExperimentLease {
    func createCorpusDocument(_ document: ContentDocument, metadata: RecordMetadata?) throws {
        guard document.owner.kind == .record, let grdbStore else { return try documents.createDocument(document) }
        guard let metadata else { throw DocumentPersistenceError.metadataRequired }
        let expected = try RecordAggregateSnapshot(metadata: metadata, document: document)
        let request = LocalRecordRequest(reference: .init(library: document.owner.object.library, invocation: .fresh(), request: .fresh()),
                                        mutation: .create(expected))
        switch try grdbStore.commitRecord(request) {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == request.reference,
                  receipt.output == expected else { throw TaskPersistenceError.corruptRecord }
        default: throw TaskPersistenceError.unavailable
        }
    }

    func applyCorpusDocument(_ edits: [DocumentEdit], context: DocumentEditContext,
                             proposal: ExperimentRecordProposal) throws -> DocumentMutation {
        guard context.owner.kind == .record, let grdbStore else { return try documents.applyDocument(edits, context: context) }
        guard let baseline = try grdbStore.readRecord(context.owner.object) else { throw TaskPersistenceError.missingObject }
        let old = baseline.metadata
        let metadata = RecordMetadata(reference: .init(object: old.reference.object, revision: proposal.revision), title: old.title,
            day: old.day, createdAt: old.createdAt, modifiedAt: proposal.modifiedAt, protection: old.protection)
        let request = LocalRecordRequest(reference: proposal.request, mutation: .edit(.init(metadata: metadata,
            expectedRevision: old.reference.revision, documentContext: context, documentEdits: edits)))
        let actual = try grdbStore.commitRecord(request)
        return try StorageExperiment.checkedRecordDocumentResult(actual, request: request, current: baseline)
    }
}

extension StorageExperiment {
    static func checkedRecordDocumentResult(_ actual: CommitOutcome<RecordAggregateSnapshot>, request: LocalRecordRequest,
                                           current: RecordAggregateSnapshot) throws -> DocumentMutation {
        let output: RecordAggregateSnapshot
        let reference: CommitRequestRef
        let changed: Bool
        switch actual {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            output = receipt.output; reference = receipt.request; changed = true
        case .noChange(let receipt): output = receipt.output; reference = receipt.request; changed = false
        case .rejected(.expectedStateMismatch): throw TaskPersistenceError.staleRevision
        default: throw TaskPersistenceError.unavailable
        }
        guard reference == request.reference else { throw TaskPersistenceError.corruptRecord }
        let expected = try RecordAggregatePreparation.apply(request.mutation, current: current)
        guard output == expected.snapshot, changed == expected.changed,
              case .edit(let edit) = request.mutation else { throw TaskPersistenceError.corruptRecord }
        let mutation = try current.document.applying(edit.documentEdits, context: edit.documentContext)
        guard mutation.document == output.document else { throw TaskPersistenceError.corruptRecord }
        // 返回前已核真实回执/快照/分支；不能仅用代算结果满足Probe后续changed/revision断言。
        return mutation
    }
    static func recordMetadata(_ document: ContentDocument, index: Int) throws -> RecordMetadata? {
        guard document.owner.kind == .record else { return nil }
        let instant = try Instant(Date(timeIntervalSince1970: Double(1_000 + index)))
        return try .init(reference: .init(object: document.owner.object, revision: .init(rawValue: StorageExperimentCorpus.id(400 + index))),
            title: nil, day: .init(year: 2026, month: 11, day: 8), createdAt: instant, modifiedAt: instant)
    }
    static func recordProposal(_ owner: DocumentOwner, index: Int) throws -> ExperimentRecordProposal {
        try .init(revision: .fresh(), modifiedAt: Instant(Date(timeIntervalSince1970: Double(2_000 + index))),
                  request: .init(library: owner.object.library, invocation: .fresh(), request: .fresh()))
    }
}
#endif
