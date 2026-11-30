import ApplicationCore
import CoreContracts
import Domain
import GRDB

extension PipelineRunStore {
    func verifyInitialTags(_ intent: PipelineRunIntent, in db: Database) throws {
        guard !intent.tagBindings.isEmpty, let step = intent.steps.first else { return }
        let literals = try ContentSearchFilterInput(step)
        for (operand, binding) in zip(literals.tags, intent.tagBindings) {
            switch operand {
            case .reference: break // 显式身份已在原输入审计核对。
            case .name(let name):
                guard try store.tagStore.findName(name, in: db)?.reference.object == binding else {
                    throw PipelineRunError.unavailableTag
                }
            }
        }
        do { try store.validateSearchCriteria(intent.query.query, in: db) }
        catch ContentSearchError.unavailableTag { throw PipelineRunError.unavailableTag }
    }

    func readSearch(_ version: PipelineRunVersion, cancellation: ContentSearchCancellation) throws -> ContentSearchSnapshot {
        try queue.read { db in
            try audit.validateExisting(db, scope: store.scope, cancellation: cancellation)
            guard let run = try PipelineRunRecord.read(version.id, in: db, scope: store.scope), run.version == version else {
                throw PipelineRunError.staleVersion
            }
            guard run.phase == .waiting, run.search == nil, run.intent.usesCurrentQuery, run.intent.query.query.hasFilters else {
                throw PipelineRunError.invalidTransition
            }
            do {
                let found = try store.searchSnapshot(run.intent.query, cancellation: cancellation, in: db)
                let tasks = found.completeHits(of: .task) ?? []
                let tags = try tasks.count == 1 ? tagWitnesses(for: tasks[0], query: found.query, in: db) : []
                return .init(id: found.id, query: found.query, hits: found.hits, status: found.status, scannedObjects: found.scannedObjects,
                    pipelineWitness: .init(version: version, tags: tags, connection: store.listReadConnection))
            } catch ContentSearchError.unavailableTag { throw PipelineRunError.unavailableTag }
        }
    }

    func qualifyFilteredTarget(_ run: PipelineRunSnapshot, in db: Database) throws {
        guard run.intent.query.query.hasFilters else { return }
        guard let hit = run.tasks?.first, let witness = run.search?.pipelineWitness else { throw PipelineRunError.invalidTransition }
        do {
            try store.validatePipelineSearchHit(hit, query: run.intent.query.query, in: db)
            guard try tagWitnesses(for: hit, query: run.intent.query.query, in: db) == witness.tags else {
                throw PipelineRunError.staleTarget
            }
        } catch ContentSearchError.unavailableTag { throw PipelineRunError.staleTarget }
          catch ContentSearchError.staleHit { throw PipelineRunError.staleTarget }
    }

    private func tagWitnesses(for hit: ContentSearchHit, query: ContentSearchQuery, in db: Database) throws -> [PipelineTagWitness] {
        let member = TagMemberRef(object: hit.object.object, kind: .task)
        return try query.directTags.sorted(by: { $0.object.rawValue.uuidString < $1.object.rawValue.uuidString }).map { tag in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM tag_memberships WHERE library=? AND tag=? AND member=?",
                                             arguments: TagRows.membershipKey(tag, member)) else { throw PipelineRunError.staleTarget }
            let edge = try TagRows.membership(row, scope: store.scope)
            guard edge.tag == tag, edge.member == member, edge.isLinked else { throw PipelineRunError.staleTarget }
            let lifecycle = try LifecycleEffect.lastRevision(of: tag, in: db).map {
                try ObjectRevision(rawValue: ParentTopologyHistory.canonicalUUID($0))
            }
            return .init(tag: tag, relation: edge.id, edgeRevision: edge.revision, lifecycleRevision: lifecycle)
        }
    }
}
