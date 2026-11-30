#if os(macOS)
import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB
import LocalData

extension WorkspaceMixedExperiment {
    static func read(_ store: TemporaryTaskStore, input: StorageExperimentInput, library: LibraryID, monitor: Monitor,
                     evidence: inout StorageExperimentEvidence) throws {
        let target = WorkspaceMixedCorpus.object(8, library: library)
        let request = ContentSearchRequest(query: .init(library: library, text: WorkspaceMixedCorpus.needle, localeIdentifier: "en"),
            budget: .init(maxObjects: 10_000, maxMatches: 20))
        let active = input.scale / 100 * 94
        let count = min(active, request.budget.maxObjects)
        let status: ContentSearchStatus = count == active ? .complete : .partial(.objectBudget)
        let matches = try monitor.measure("mixedOwnTextSearch", count: input.samples, evidence: &evidence) {
            let result = try store.search(request, cancellation: .init())
            guard result.status == status, result.scannedObjects == count, result.knownCount == 1,
                  let hit = result.hit(for: target), hit.kind == .record, hit.title == nil else {
                throw TaskPersistenceError.corruptRecord
            }
            return result
        }
        guard let result = matches.last, let hit = result.hit(for: target), let location = hit.locations.first else {
            throw TaskPersistenceError.corruptRecord
        }
        evidence.searchCoverage = result.status == .complete ? "complete" : "partial"
        evidence.searchScannedObjects = result.scannedObjects
        _ = try monitor.measure("mixedOpenSearchHit", count: input.samples, evidence: &evidence) {
            let opened = try store.openSearchHit(result, object: target, location: location)
            guard opened.hit == hit, let located = opened.location, located.object.owner.object == target,
                  located.object.document.version == hit.documentVersion,
                  try located.object.document.text(at: located.location) == WorkspaceMixedCorpus.needle else {
                throw TaskPersistenceError.corruptRecord
            }
        }
        try readTrash(store, scale: input.scale, samples: input.samples, library: library, monitor: monitor, evidence: &evidence)
        try readRealRelations(store, library: library, monitor: monitor, evidence: &evidence)
    }

    private static func readTrash(_ store: TemporaryTaskStore, scale: Int, samples: Int, library: LibraryID,
                                  monitor: Monitor, evidence: inout StorageExperimentEvidence) throws {
        let query = TrashQuery(text: .init(library: library, text: "", localeIdentifier: "en"))
        let indices = [99, 95, 91, 87, 47, 7].map { scale - 100 + $0 }
        let expected = indices.map { WorkspaceMixedCorpus.object($0, library: library) }
        let stamps = try indices.map(WorkspaceMixedCorpus.time)
        let pages = try monitor.measure("mixedRecentTrashFirstPage", count: samples, evidence: &evidence) {
            let page = try store.readTrashPage(query, limit: 3, scanLimit: 3, after: nil)
            guard page.items.map(\.tombstone.object) == Array(expected.prefix(3)),
                  page.items.map(\.recycledAt) == Array(stamps.prefix(3)), page.next != nil else {
                throw TaskPersistenceError.corruptRecord
            }
            return page
        }
        guard let after = pages.last?.next else { throw TaskPersistenceError.corruptRecord }
        _ = try monitor.measure("mixedRecentTrashContinuation", count: samples, evidence: &evidence) {
            let page = try store.readTrashPage(query, limit: 3, scanLimit: 3, after: after)
            guard page.items.map(\.tombstone.object) == Array(expected.suffix(3)),
                  page.items.map(\.recycledAt) == Array(stamps.suffix(3)), (page.next != nil) == (scale > 100) else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }

    private static func readRealRelations(_ store: TemporaryTaskStore, library: LibraryID, monitor: Monitor,
                                          evidence: inout StorageExperimentEvidence) throws {
        try monitor.phase("mixedReadRelationships", evidence: &evidence) { report in
            let source = WorkspaceMixedCorpus.object(0, library: library)
            let version = ContentVersionRef(object: source, contentRevision: StorageExperimentCorpus.revision)
            let opened = try monitor.sample(evidence: &report) { try store.openResourceVersion(version) }
            let bytes = Data("Managed own bytes 0".utf8)
            let target = WorkspaceMixedCorpus.object(8, library: library)
            let reader = WorkspaceMixedCorpus.object(48, library: library)
            let tag = WorkspaceMixedCorpus.object(96, library: library)
            let member = TagMemberRef(object: target, kind: .record)
            let actual = try monitor.sample(evidence: &report) { try opened.source.read(offset: 0, maximumByteCount: bytes.count) }
            let backlinks = try monitor.sample(evidence: &report) { try store.readBacklinks(to: target) }
            let membership = try monitor.sample(evidence: &report) { try store.readTagMembership(tag, member: member) }
            guard actual == bytes, backlinks.contains(where: { $0.source.owner == reader }), membership?.isLinked == true else {
                throw TaskPersistenceError.corruptRecord
            }
        }
    }

    struct Edit {
        let receipt: RecordAggregateSnapshot
        let request: LocalRecordRequest
    }

    static func edit(_ store: TemporaryTaskStore, library: LibraryID, monitor: Monitor,
                     evidence: inout StorageExperimentEvidence) throws -> Edit {
        let target = WorkspaceMixedCorpus.object(9, library: library)
        let fetched = try monitor.measure("mixedReadRecordForEdit", evidence: &evidence) { try store.readRecord(target) }
        guard let old = fetched.first ?? nil else { throw TaskPersistenceError.missingObject }
        let operation = try recordEdit(old, step: 2, library: library)
        let proposed = try RecordAggregatePreparation.apply(operation.mutation, current: old)
        let edited = try monitor.measure("mixedRecordEdit", evidence: &evidence) {
            try committed(store.commitRecord(operation), operation.reference)
        }
        let editedBlock = BodyLocation(owner: target, position: .block(.init(rawValue: StorageExperimentCorpus.id(30))))
        guard let actual = edited.first, actual == proposed.snapshot,
              actual.document.revision != old.document.revision, actual.metadata.reference.revision != old.metadata.reference.revision,
              actual.document.owner == old.document.owner, actual.metadata.reference.object == target,
              actual.document.blocks.dropFirst().elementsEqual(old.document.blocks.dropFirst()),
              actual.document.blocks.first?.id == old.document.blocks.first?.id,
              try actual.document.text(at: editedBlock) == WorkspaceMixedCorpus.editText else { throw TaskPersistenceError.corruptRecord }
        let edit = Edit(receipt: actual, request: operation)
        _ = try monitor.measure("mixedRecordResolve", evidence: &evidence) {
            try verifyResolved(edit, in: store)
        }
        _ = try monitor.measure("mixedRecordNoChange", evidence: &evidence) {
            let operation = try recordEdit(edit.receipt, step: 3, library: library)
            guard case .noChange(let receipt) = try store.commitRecord(operation),
                  receipt.request == operation.reference, receipt.output == edit.receipt else { throw TaskPersistenceError.corruptRecord }
        }
        _ = try monitor.measure("mixedBusinessHistory", evidence: &evidence) {
            let history = try store.readBusinessHistory()
            guard let newest = history.events.first, newest.request == edit.request.reference, newest.kind == .recordEdit else {
                throw TaskPersistenceError.corruptRecord
            }
        }
        return edit
    }

    static func reopen(_ input: StorageExperimentInput, edited: Edit, library: LibraryID, monitor: Monitor,
                       evidence: inout StorageExperimentEvidence) throws {
        try monitor.phase("mixedReopenOSCacheRetained", evidence: &evidence) { report in
            let lease = try monitor.sample(evidence: &report) { try StorageExperiment.open(input, root: monitor.root, library: library) }
            defer { try? lease.close() }
            guard let reopened = lease.grdbStore else { throw TaskPersistenceError.invalidOccurrence }
            report.secondWriterSettings = try monitor.sample(evidence: &report) { try StorageExperiment.checkedWriterSettings(lease, input: input) }
            let record = try monitor.sample(evidence: &report) { try reopened.readRecord(edited.receipt.metadata.reference.object) }
            guard record == edited.receipt else { throw TaskPersistenceError.corruptRecord }
            try monitor.sample(evidence: &report) { try verifyResolved(edited, in: reopened) }
        }
        try verifyCounts(monitor: monitor, evidence: &evidence)
    }

    private static func recordEdit(_ current: RecordAggregateSnapshot, step: Int, library: LibraryID) throws -> LocalRecordRequest {
        let old = current.metadata, document = current.document
        let revision = ObjectRevision(rawValue: StorageExperimentCorpus.id(66))
        let metadata = RecordMetadata(reference: .init(object: old.reference.object, revision: revision), title: old.title,
            day: old.day, createdAt: old.createdAt, modifiedAt: try WorkspaceMixedCorpus.time(110_000), protection: old.protection)
        let owner = document.owner, version = ContentRevision(rawValue: StorageExperimentCorpus.id(67))
        let edits: [DocumentEdit] = step == 2 ? [.replaceText(.init(rawValue: StorageExperimentCorpus.id(30)), WorkspaceMixedCorpus.editText)] : []
        let change = RecordAggregateEdit(metadata: metadata, expectedRevision: old.reference.revision,
            documentContext: .init(owner: owner, expectedRevision: document.revision, newRevision: version), documentEdits: edits)
        return .init(reference: WorkspaceMixedCorpus.request(9, step: step, library: library), mutation: .edit(change))
    }

    private static func verifyResolved(_ edit: Edit, in store: TemporaryTaskStore) throws {
        guard case .alreadyCommitted(let receipt)? = try store.resolveRecord(edit.request.reference),
              receipt.request == edit.request.reference, receipt.output == edit.receipt else {
            throw TaskPersistenceError.corruptRecord
        }
    }

    private static func verifyCounts(monitor: Monitor, evidence: inout StorageExperimentEvidence) throws {
        try monitor.phase("mixedIndependentCounts", evidence: &evidence) { report in
            var configuration = Configuration()
            configuration.readonly = true
            let path = monitor.root.appendingPathComponent("tasks.sqlite").path
            let db = try monitor.sample(evidence: &report) { try DatabaseQueue(path: path, configuration: configuration) }
            defer { try? db.close() }
            let names = ["objects", "tasks", "records", "occurrences", "documents", "resources", "bookmarks", "collections", "tags",
                         "resource_versions", "requests", "business_effects"]
            let columns = names.map { "(SELECT COUNT(*) FROM \($0)) AS \($0)" } +
                ["(SELECT COUNT(*) FROM issued_content_revisions WHERE kind='document') AS documentVersions"]
            let counts = try monitor.sample(evidence: &report) {
                try db.read { db in
                    guard let row = try Row.fetchOne(db, sql: "SELECT " + columns.joined(separator: ",")) else {
                        throw TaskPersistenceError.corruptRecord
                    }
                    return (names + ["documentVersions"]).map { row[$0] as Int }
                }
            }
            guard counts.prefix(9).elementsEqual([report.completed, report.tasks, report.records, report.occurrences,
                                                  report.documents, report.resources ?? 0, report.bookmarks ?? 0,
                                                  report.collections ?? 0, report.tags ?? 0]) else { throw TaskPersistenceError.corruptRecord }
            report.resourceVersions = counts[9]
            report.requests = counts[10]; report.effects = counts[11]; report.documentVersions = counts[12]
        }
    }
}
#endif
