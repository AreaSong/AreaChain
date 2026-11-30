import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation
enum CoreCollectionListMode: String, Sendable { case active, recycled }

struct CoreCollectionIntent: Sendable {
    let request: LocalCollectionRequest
    let expected: CollectionSnapshot
    let changed: Bool
    let creator: CoreCollectionDraftSubmission?
    let editor: CoreCollectionDraftSubmission?
    let command: CoreCommandSubmission?
}

/// 集合只保存成员引用。旧请求回执证明旧效果，当前页面永远按当前集合读取，不复活或降级它。
@MainActor @Observable final class CoreCollectionsSession {
    var port: any CollectionPersistencePort
    let parents: CoreCollectionParents?
    let library: LibraryID
    let buffer: CoreCommandBuffer
    let clock: () -> Date
    private var verifiedStoredResults: [CommitRequestRef: CollectionStoredResult] = [:]
    private var knownVersions: [ObjectRevisionRef: CollectionSnapshot] = [:]
    private var currentVersions: [ObjectRef: ObjectRevisionRef] = [:]
    private var retiredVersions: Set<ObjectRevisionRef> = []
    private var tombstones: [ObjectRef: CollectionSnapshot] = [:]
    private var intents: [CommitRequestRef: CoreCollectionIntent] = [:]
    private(set) var pending: [ObjectRef: CommitRequestRef] = [:]
    private(set) var creator: CoreCollectionCreateDraft
    private(set) var drafts: [ObjectRef: CoreCollectionEditDraft] = [:]
    private(set) var editing: ObjectRef?
    var inspectedTombstone: CollectionSnapshot?
    var inspectionTab: UUID?
    var inspectionID = UUID()
    private(set) var items: [CollectionSnapshot] = []
    private(set) var next: ObjectID?
    private(set) var recycledItems: [CollectionSnapshot] = []
    private var recycledNext: ObjectID?
    private(set) var listMode: CoreCollectionListMode = .active
    var displayedItems: [CollectionSnapshot] { listMode == .active ? items : recycledItems }
    var displayedNext: ObjectID? { listMode == .active ? next : recycledNext }
    var recycledDrafts: [CoreCollectionEditDraft] {
        drafts.values.filter {
            let object = $0.baseline.reference.object
            return $0.isDirty && object != editing && currentVersions[object] == tombstones[object]?.reference && tombstones[object] != nil
        }
            .sorted { $0.baseline.reference.object.object.rawValue.uuidString < $1.baseline.reference.object.object.rawValue.uuidString }
    }
    private(set) var work: Task<Void, Never>?
    private(set) var messageKey = "collections.ready"
    var memberKind = "task"
    var memberName = ""
    var memberVersion = ""
    var onFeedback: ((String) -> Void)?
    var onDisplaySnapshot: ((CollectionSnapshot) -> Void)?
    var onSmartSelection: ((CollectionSnapshot?) -> Void)?
    var onSmartMountChanged: (() -> Void)?
    var smartSearch: CoreSmartCollectionSearch?
    var smartReturn: CoreSmartCollectionReturn?
    var smartMount = UUID()
    var smartReload: Task<Void, Never>?
    var activeDraft: CoreCollectionEditDraft? { editing.flatMap { drafts[$0] } }
    var canClose: Bool {
        work == nil && parents?.canClose != false && pending.isEmpty && !creator.isDirty && !drafts.values.contains(where: \.isDirty)
    }
    var closeIssue: String {
        if parents?.pendingReference != nil { return "collections.parent.uncertain" }
        if parents?.work != nil { return "collections.parent.processing" }
        return "collections.unsaved"
    }
    var pendingReferences: [CommitRequestRef] { pending.values.sorted { $0.request.rawValue.uuidString < $1.request.rawValue.uuidString } }
    init(port: any CollectionPersistencePort, library: LibraryID, commandBuffer: CoreCommandBuffer, clock: @escaping () -> Date = { .now }) {
        self.port = port; self.library = library; buffer = commandBuffer; self.clock = clock; creator = .init(library: library)
        parents = (port as? any CollectionParentPersistencePort).map { .init(port: $0, library: library, buffer: commandBuffer) }
    }
    func replacePort(_ port: any CollectionPersistencePort) throws {
        guard canClose else { throw CoreCollectionFailure.unresolved }
        if let parents {
            guard let graph = port as? any CollectionParentPersistencePort else { throw CoreCollectionFailure.invalidInput }
            parents.replacePort(graph)
        }
        self.port = port
        retireSmartSearch()
        onSmartMountChanged?()
    }
    func reload(more: Bool = false, mode requested: CoreCollectionListMode? = nil, command: CoreCommandSubmission? = nil) throws {
        try idle()
        let mode = requested ?? listMode
        let cursor = more ? (mode == .active ? next : recycledNext) : nil, port = port
        guard !more || (mode == listMode && cursor != nil) else { throw CoreCollectionFailure.invalidInput }
        start {
            let page = try await Self.io {
                try mode == .active ? port.listCollections(limit: 50, after: cursor) : port.listRecycledCollections(limit: 50, after: cursor)
            }
            guard page.items.count <= 50, Set(page.items.map(\.reference.object)).count == page.items.count else { throw CoreCollectionFailure.invalidInput }
            var previous = cursor?.rawValue.uuidString ?? ""
            var restorationChecks: [CollectionRestorationCheck] = []
            for item in page.items {
                guard item.isDeleted == (mode == .recycled) else { throw CoreCollectionFailure.invalidInput }
                let key = item.reference.object.object.rawValue.uuidString
                guard key > previous else { throw CoreCollectionFailure.invalidInput }; previous = key
                restorationChecks += try self.checksForCandidate(item, deleted: mode == .recycled)
            }
            if let next = page.next {
                guard page.items.count == 50, next == page.items.last?.reference.object.object, next != cursor else { throw CoreCollectionFailure.invalidInput }
            }
            try await self.confirmRestorations(restorationChecks)
            let displayed: [CollectionSnapshot]
            if more {
                // 搜索或直接打开可能已把后续页的对象放进列表，游标仍只随已验证页推进。
                var merged = Dictionary(uniqueKeysWithValues: self.displayedItems.map { ($0.reference.object, $0) })
                for item in page.items { merged[item.reference.object] = item }
                displayed = merged.values.sorted { $0.reference.object.object.rawValue.uuidString < $1.reference.object.object.rawValue.uuidString }
            } else {
                displayed = page.items
            }
            page.items.forEach(self.remember)
            if mode == .active {
                self.items = displayed; self.next = page.next
                for item in page.items {
                    self.recycledItems.removeAll { $0.reference.object == item.reference.object }
                    self.onDisplaySnapshot?(item)
                }
            } else {
                self.recycledItems = displayed; self.recycledNext = page.next
                page.items.forEach(self.hideTombstone)
            }
            self.listMode = mode
            if mode == .recycled { self.clearSmartSearch() }
            if let command { self.buffer.acknowledge(command) }; self.feedback("collections.listed")
        }
    }
    func open(_ lookup: CollectionTargetLookup, command: CoreCommandSubmission? = nil,
              expected: ObjectRevisionRef? = nil, requiresHierarchy: Bool = false, requiresSmart: Bool = false,
              beforePresent: (@MainActor () async throws -> Void)? = nil, stillPresented: (() -> Bool)? = nil,
              waitForSmartResults: Bool = false, onFailure: ((Error) -> Void)? = nil) throws {
        try idle(); let port = port
        parents?.invalidateSelectionRead()
        start(onFailure: onFailure) {
            let value = try await Self.io { try port.readCollectionTarget(lookup) }
            try await self.qualify(value, deleted: false); try self.match(value, lookup: lookup)
            guard !requiresSmart || value.kind == .smart else { throw CoreCollectionFailure.invalidInput }
            if let expected, value.reference != expected { throw CoreCollectionFailure.invalidInput }
            guard command.map(self.buffer.matches) != false else { throw ContentSearchError.staleHit }
            try await beforePresent?()
            self.inspectedTombstone = nil
            self.inspectionTab = nil
            self.remember(value)
            let object = value.reference.object
            if let draft = self.drafts[object] {
                if !draft.isDirty, self.pending[object] == nil { self.drafts[object] = .init(value) }
            } else { self.drafts[object] = .init(value) }
            self.editing = object; self.upsert(value)
            if value.kind == .smart { self.listMode = .active }
            self.onSmartSelection?(value.query == nil ? nil : value)
            let refreshed = await self.parents?.refreshSelection(self)
            guard stillPresented?() ?? true else { return }
            if requiresHierarchy, refreshed != true { self.feedback("collections.parent.readFailed"); return }
            if waitForSmartResults {
                await self.finishSmartRefresh(command, stillPresented: stillPresented)
                return
            }
            if let command { self.buffer.acknowledge(command) }; self.feedback("collections.ready")
        }
    }
    func delete(_ lookup: CollectionTargetLookup, command: CoreCommandSubmission? = nil) throws {
        try idle(); let port = port
        start {
            let old = try await Self.io { try port.readCollectionTarget(lookup) }
            try await self.qualify(old, deleted: false); try self.match(old, lookup: lookup); try self.clean(old.reference.object)
            let effectiveAt = try Instant(self.clock()), revision = ObjectRevision.fresh()
            let time = max(effectiveAt, old.modifiedAt)
            let value = try CollectionSnapshot(reference: .init(object: old.reference.object, revision: revision), title: old.title,
                createdAt: old.createdAt, modifiedAt: time, protection: old.protection, isDeleted: true, contents: old.contents)
            let mutation = LocalCollectionMutation.delete(.init(object: old.reference.object, expectedRevision: old.reference.revision,
                newRevision: revision, modifiedAt: time, effectiveAt: effectiveAt))
            _ = try await self.commit(self.freeze(mutation, expected: value, changed: true, creator: nil,
                editor: self.drafts[old.reference.object]?.submission, command: command))
        }
    }

    func restore(_ lookup: CollectionTargetLookup, revision expected: ObjectRevision?, command: CoreCommandSubmission? = nil,
                 beforeCommit: (() throws -> Void)? = nil) throws {
        try idle()
        if case .reference(let object) = lookup { try clean(object) }
        let port = port
        start {
            let old = try await Self.io { try port.readCollectionRestoreTarget(lookup) }
            try self.match(old, lookup: lookup); try self.clean(old.reference.object)
            if let expected, old.reference.revision != expected { self.feedback("collections.rejected"); return }
            if case .name = lookup, !old.isDeleted { throw CoreCollectionFailure.invalidInput }
            try await self.qualify(old, deleted: true)
            try self.clean(old.reference.object)
            try beforeCommit?()
            self.remember(old)
            if old.isDeleted { self.hideTombstone(old) }
            let revision = ObjectRevision.fresh(), effectiveAt = try Instant(self.clock())
            let time = max(effectiveAt, old.modifiedAt)
            let value = old.isDeleted ? try self.restored(old, revision: revision, time: time) : old
            let mutation = LocalCollectionMutation.restore(.init(object: old.reference.object, expectedRevision: old.reference.revision,
                newRevision: revision, modifiedAt: time, effectiveAt: effectiveAt))
            let intent = self.freeze(mutation, expected: value, changed: old.isDeleted, creator: nil, editor: nil, command: command)
            _ = try await self.commit(intent)
        }
    }

   func recover(_ ref: CommitRequestRef, retry: Bool, command: CoreCommandSubmission? = nil) throws {
        try idle(); guard ref.library == library else { throw CoreCollectionFailure.invalidInput }
        guard let intent = intents[ref], pending[intent.request.mutation.target] == ref else {
            start { try await self.verifyStoredResult(ref, command: command) }; return
        }
        let port = port
        start {
            let saved: Bool
            if let result = try await Self.io({ try port.resolveCollection(ref) }) { saved = try await self.consume(result, intent: intent) }
            else if retry { saved = try await self.commit(intent) }
            else { self.feedback("collections.uncertain"); return }
            if saved, let command { self.buffer.acknowledge(command) }
        }
    }
    func discard(_ object: ObjectRef?, command: CoreCommandSubmission? = nil) throws {
        try idle()
        if let object {
            guard pending[object] == nil else { throw CoreCollectionFailure.unresolved }
            drafts.removeValue(forKey: object)
            if editing == object { editing = nil; parents?.clearSelection(); clearSmartSearch() }
        } else {
            guard pending[creator.object] == nil else { throw CoreCollectionFailure.unresolved }; creator = .init(library: library)
        }
        if let command { buffer.acknowledge(command) }; feedback("collections.ready")
    }
    func openMember(_ lookup: CollectionTargetLookup, member: RelationID, command: CoreCommandSubmission? = nil,
                    perform: @escaping (CollectionMemberTarget, CoreCommandSubmission?) throws -> Bool) throws {
        try idle()
        start {
            let value = try await self.readCurrent(lookup)
            guard value.kind == .manual else { throw CoreCollectionFailure.smartMembers }
            guard let found = value.members.first(where: { $0.id == member }) else { throw CoreCollectionFailure.invalidInput }
            if try perform(found.target, command) {
                if let command { self.buffer.acknowledge(command) }; self.feedback("collections.ready")
            }
        }
    }
    func readHierarchyHistoryTarget(_ lookup: CollectionTargetLookup) async throws -> CollectionSnapshot {
        guard case .reference(let object) = lookup else { return try await readCurrent(lookup) }
        let port = port
        guard let value = try await Self.io({ try port.readCollection(object) }) else { throw CoreCollectionFailure.invalidInput }
        try match(value, lookup: lookup)
        try await qualify(value, deleted: true)
        remember(value)
        return value
    }

    func submit(_ mutation: LocalCollectionMutation, expected: CollectionSnapshot, changed: Bool,
                        creator: CoreCollectionDraftSubmission?, editor: CoreCollectionDraftSubmission?, command: CoreCommandSubmission?) {
        let intent = freeze(mutation, expected: expected, changed: changed, creator: creator, editor: editor, command: command)
        start { _ = try await self.commit(intent) }
    }
    func freeze(_ mutation: LocalCollectionMutation, expected: CollectionSnapshot, changed: Bool,
                        creator: CoreCollectionDraftSubmission?, editor: CoreCollectionDraftSubmission?, command: CoreCommandSubmission?) -> CoreCollectionIntent {
        let request = LocalCollectionRequest(reference: .init(library: library, invocation: .fresh(), request: .fresh()), mutation: mutation)
        let intent = CoreCollectionIntent(request: request, expected: expected, changed: changed, creator: creator, editor: editor, command: command)
        intents[request.reference] = intent; pending[mutation.target] = request.reference; return intent
    }
    func commit(_ intent: CoreCollectionIntent) async throws -> Bool {
        let port = port, result = try await Self.io { try port.commitCollection(intent.request) }
        return try await consume(result, intent: intent)
    }
    private func consume(_ result: CommitOutcome<CollectionSnapshot>, intent: CoreCollectionIntent) async throws -> Bool {
        let ref = intent.request.reference, object = intent.request.mutation.target
        switch result {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard intent.changed, receipt.request == ref, receipt.output == intent.expected else { throw CoreCollectionFailure.invalidInput }
        case .noChange(let receipt):
            guard !intent.changed, receipt.request == ref, receipt.output == intent.expected else { throw CoreCollectionFailure.invalidInput }
        case .indeterminate(let returned):
            guard returned == ref else { throw CoreCollectionFailure.invalidInput }; feedback("collections.uncertain"); return false
        case .rejected(let reason):
            if pending[object] == ref { pending.removeValue(forKey: object) }
            intents.removeValue(forKey: ref)
            feedback(reason == .referenceUnavailable && intent.expected.query != nil ? "content.search.unavailableTag" : "collections.rejected")
            return false
        }
        try recordHistoricalTombstone(intent.expected)
        if pending[object] == ref { noteReceipt(intent); pending.removeValue(forKey: object) }
        intents.removeValue(forKey: ref)
        if let command = intent.command { buffer.acknowledge(command) }
        if let original = intent.creator, creator.id == original.id {
            let later = creator.title.utf8.elementsEqual(original.title.utf8) ? "" : creator.title
            creator = .init(library: library, title: later, query: creator.query == original.query ? nil : creator.query)
        }
        if case .restore = intent.request.mutation {
            feedback(intent.changed ? "collections.restored" : "collections.alreadyActive")
        } else {
            feedback("collections.saved")
        }
        // 已确认效果与当前读取分开；刷新失败不把已确认提交重新标成未知。
        do {
            let current = try await reconcile(object, expected: intent.expected, editor: intent.editor)
            if current.reference != intent.expected.reference {
                knownVersions[intent.expected.reference] = intent.expected
                retiredVersions.insert(intent.expected.reference)
            }
        }
        catch { feedback("collections.savedRefreshFailed") }; return true
    }
    private func verifyStoredResult(_ ref: CommitRequestRef, command: CoreCommandSubmission?) async throws {
        let port = port
        guard let stored = try await Self.io({ try port.readCollectionResult(ref) }) else {
            feedback("collections.historyUnavailable"); return
        }
        guard stored.request.reference == ref, stored.request.reference.library == library else { throw CoreCollectionFailure.invalidInput }
        let checked = try CollectionStoredResult(request: stored.request, baseline: stored.baseline,
            output: stored.output, commitID: stored.commitID)
        guard checked == stored else { throw CoreCollectionFailure.invalidInput }
        if let old = verifiedStoredResults[ref], old != stored { throw CoreCollectionFailure.invalidInput }
        let history = [stored.baseline, stored.output].compactMap { $0 }
        for value in history {
            if let old = knownVersions[value.reference], old != value { throw CoreCollectionFailure.invalidInput }
        }
        if let tombstone = history.last(where: \.isDeleted) { try recordHistoricalTombstone(tombstone) }
        // 历史成功只读核对，不注册为可写intent；随后缺结果也不能回退到commit。
        let current = try await reconcile(stored.request.mutation.target, historical: stored)
        verifiedStoredResults[ref] = stored
        for value in history where value.reference != current.reference {
            knownVersions[value.reference] = value; retiredVersions.insert(value.reference)
        }
        if let command { buffer.acknowledge(command) }
        feedback(current.isDeleted ? "collections.verifiedDeleted" : "collections.verified")
    }
    private func reconcile(_ object: ObjectRef, expected: CollectionSnapshot? = nil,
                           editor: CoreCollectionDraftSubmission? = nil, historical: CollectionStoredResult? = nil) async throws -> CollectionSnapshot {
        let port = port
        guard let current = try await Self.io({ try port.readCollection(object) }) else { throw CoreCollectionFailure.invalidInput }
        guard current.reference.object == object else { throw CoreCollectionFailure.invalidInput }
        let historicalTombstone = [historical?.baseline, historical?.output, expected].compactMap { $0 }.last(where: \.isDeleted)
        try await qualify(current, deleted: true, historical: historicalTombstone)
        if let receipt = historical?.output ?? expected {
            guard current.createdAt == receipt.createdAt, current.modifiedAt.value >= receipt.modifiedAt.value,
                  current.reference != receipt.reference || current == receipt else { throw CoreCollectionFailure.invalidInput }
        }
        if let historical {
            if historical.commitID != nil, let baseline = historical.baseline,
               current.reference == baseline.reference, current.reference != historical.output.reference { throw CoreCollectionFailure.invalidInput }
        }
        remember(current)
        if current.isDeleted {
            hideTombstone(current)
            recycledItems.removeAll { $0.reference.object == object }
            recycledItems.append(current)
            recycledItems.sort { $0.reference.object.object.rawValue.uuidString < $1.reference.object.object.rawValue.uuidString }
            await parents?.refreshSelection(self)
            return current
        }
        upsert(current)
        if let draft = drafts[object], let editor, editor.id == draft.id, current == expected {
            if draft.title.utf8.elementsEqual(editor.title.utf8) { draft.title = current.title }
            if draft.query == editor.query { draft.query = current.query }
            draft.baseline = current
        } else if drafts[object]?.isDirty != true { drafts[object] = .init(current) }
        if editing == nil { editing = object }
        if editing == object { onSmartSelection?(current.query == nil ? nil : current) }
        await parents?.refreshSelection(self)
        return current
    }
    func clean(_ object: ObjectRef) throws {
        guard pending[object] == nil else { throw CoreCollectionFailure.unresolved }
        guard drafts[object]?.isDirty != true else { throw CoreCollectionFailure.dirtyDraft }
    }
    func qualifyHierarchySnapshots(_ values: [CollectionSnapshot]) async throws -> [CollectionRestorationCheck] {
        let checks = try values.flatMap { try checksForCandidate($0, deleted: true) }
        try await confirmRestorations(checks)
        return checks
    }

    func rememberHierarchySnapshots(_ values: [CollectionSnapshot], proof: [CollectionRestorationCheck]) throws {
        let required = try values.flatMap { try checksForCandidate($0, deleted: true) }
        guard required.allSatisfy(proof.contains) else { throw CoreCollectionFailure.invalidInput }
        values.forEach(remember)
    }
    func qualify(_ value: CollectionSnapshot, deleted: Bool, historical: CollectionSnapshot? = nil) async throws {
        try await confirmRestorations(checksForCandidate(value, deleted: deleted, historical: historical))
    }
    private func checksForCandidate(_ value: CollectionSnapshot, deleted: Bool,
                                    historical: CollectionSnapshot? = nil) throws -> [CollectionRestorationCheck] {
        guard value.reference.object.library == library, value.protection == .ordinary,
              deleted || !value.isDeleted, value.members.allSatisfy({ $0.target.object.library == library }),
              !retiredVersions.contains(value.reference) else {
            throw CoreCollectionFailure.invalidInput
        }
        if let known = knownVersions[value.reference], known != value { throw CoreCollectionFailure.invalidInput }
        if let reference = currentVersions[value.reference.object], let known = knownVersions[reference] {
            guard value.kind == known.kind, value.createdAt == known.createdAt,
                  value.modifiedAt.value >= known.modifiedAt.value else { throw CoreCollectionFailure.invalidInput }
        }
        guard !value.isDeleted else { return [] }
        let observed = [tombstones[value.reference.object], historical].compactMap { $0 }.filter(\.isDeleted)
        return observed.map { .init(from: $0, to: value) }
    }
    private func confirmRestorations(_ checks: [CollectionRestorationCheck]) async throws {
        guard !checks.isEmpty else { return }
        let port = port
        guard try await Self.io({ try port.confirmsCollectionRestorations(checks) }) else {
            throw CoreCollectionFailure.invalidInput
        }
    }
    private func remember(_ value: CollectionSnapshot) {
        let object = value.reference.object
        if let old = currentVersions[object], old != value.reference { retiredVersions.insert(old) }
        knownVersions[value.reference] = value; currentVersions[object] = value.reference
        if value.isDeleted { tombstones[object] = value }
    }
    private func recordHistoricalTombstone(_ value: CollectionSnapshot) throws {
        guard value.isDeleted else { return }
        let object = value.reference.object
        if let known = knownVersions[value.reference], known != value { throw CoreCollectionFailure.invalidInput }
        knownVersions[value.reference] = value
        // 已核回执可以补上首个墓碑锚，不可覆盖后来已观察的墓碑或活动头。
        if tombstones[object] == nil { tombstones[object] = value }
    }
    private func noteReceipt(_ intent: CoreCollectionIntent) {
        let value = intent.expected, object = value.reference.object
        guard !value.isDeleted else { return }
        let baseline: ObjectRevision?
        switch intent.request.mutation {
        case .create: baseline = nil
        case .replace(_, let revision): baseline = revision
        case .delete(let deletion), .restore(let deletion): baseline = deletion.expectedRevision
        }
        guard !retiredVersions.contains(value.reference), tombstones[object] == nil else { return }
        if currentVersions[object] == nil || currentVersions[object]?.revision == baseline || currentVersions[object] == value.reference { remember(value) }
    }
    private func upsert(_ value: CollectionSnapshot) {
        recycledItems.removeAll { $0.reference.object == value.reference.object }
        if let index = items.firstIndex(where: { $0.reference.object == value.reference.object }) { items[index] = value }
        else { items.append(value); items.sort { $0.reference.object.object.rawValue.uuidString < $1.reference.object.object.rawValue.uuidString } }
        onDisplaySnapshot?(value)
    }

    private func hideTombstone(_ value: CollectionSnapshot) {
        let object = value.reference.object
        items.removeAll { $0.reference.object == object }
        guard drafts[object]?.isDirty != true, pending[object] == nil else { return }
        drafts.removeValue(forKey: object)
        if editing == object { editing = nil; parents?.clearSelection(); clearSmartSearch() }
    }
    func feedback(_ key: String) { messageKey = key; onFeedback?(key) }
    func start(onFailure: ((Error) -> Void)? = nil, _ body: @escaping @MainActor () async throws -> Void) {
        feedback("collections.processing")
        work = Task {
            defer { self.work = nil }
            do { try await body() }
            catch {
                if let onFailure { onFailure(error); return }
                if (error as? ContentSearchError) == .staleHit { return }
                switch error as? CoreCollectionFailure {
                case .dirtyDraft: self.feedback("collections.dirty")
                case .smartMembers: self.feedback("collections.smart.membersUnavailable")
                default: self.feedback(self.pending.isEmpty ? "collections.failed" : "collections.uncertain")
                }
            }
        }
    }
    nonisolated static func io<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try body() }.value
    }
}

extension CoreCollectionsSession {
    func readCurrent(_ lookup: CollectionTargetLookup) async throws -> CollectionSnapshot {
        let port = port, value = try await Self.io { try port.readCollectionTarget(lookup) }
        try await qualify(value, deleted: false); try match(value, lookup: lookup); remember(value); return value
    }
    func tagTarget(_ lookup: CollectionTargetLookup) throws -> ObjectRef { try port.readCollectionTarget(lookup).reference.object }
    func allowsHistoryChange(_ object: ObjectRef) -> Bool { work == nil && pending[object] == nil && drafts[object]?.isDirty != true }

    func refreshAfterHistory(_ object: ObjectRef) async -> Bool {
        do {
            let port = port
            guard let value = try await Self.io({ try port.readCollection(object) }) else { return false }
            try await qualify(value, deleted: true)
            guard work == nil, pending[object] == nil else { return false }
            remember(value)
            if value.isDeleted { hideTombstone(value) }
            else {
                upsert(value)
                if let draft = drafts[object], !draft.isDirty { drafts[object] = .init(value) }
                if editing == object, value.query != nil { onSmartSelection?(value) }
            }
            return true
        } catch { return false }
    }
}
