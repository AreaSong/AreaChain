import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@MainActor final class CoreSearchFixture {
    let task: CoreTaskSessionFixture
    let port: CoreSearchBarrierPort
    var records: CoreRecordSession { workspace.records }
    let workspace: CoreWorkspaceSession
    var search: CoreSearchSession { workspace.search! }
    init(durablePipeline: Bool = true) throws {
        let task = try CoreTaskSessionFixture()
        self.task = task; port = CoreSearchBarrierPort(task.store)
        let navigation = WorkspaceNavigation(boardSelection: BoardSelection())
        navigation.selectedTab = .allItems
        workspace = try CoreWorkspaceAssembly(tasks: task.session, recordPort: task.store,
            objects: task.store, search: port, navigation: navigation).makeWorkspace()
        if !durablePipeline { workspace.pipeline.install(nil, library: task.library) }
    }
    func seedTask(_ title: String, body: String = "body") throws -> TaskAggregateSnapshot {
        let mutation = try CoreTaskRequests.mutation(.create, fields: ["title": title, "body": body], item: nil, library: task.library)
        guard case .committed(let receipt) = try task.store.commit(.init(reference: task.request(), mutation: mutation)) else {
            throw CoreSearchFixtureError.unexpectedOutcome
        }
        return receipt.output
    }
    func seedPipelineTag(_ name: String, for item: TaskAggregateSnapshot) throws -> LibraryTag {
        let object = ObjectRef(library: task.library, object: .fresh())
        let tag = try LibraryTag(reference: .init(object: object, revision: .fresh()), name: name)
        guard case .committed = try task.store.commitTag(.init(reference: task.request(), mutation: .create(tag))) else {
            throw CoreSearchFixtureError.unexpectedOutcome
        }
        let edge = TagMembership(tag: object, member: .init(object: item.definition.reference.object, kind: .task),
            id: .fresh(), revision: .fresh(), isLinked: true)
        let edit = TagMembershipEdit(tag: tag.reference, expectedRevision: nil, proposed: edge)
        guard case .committed = try task.store.commitTag(.init(reference: task.request(), mutation: .membership(edit))) else {
            throw CoreSearchFixtureError.unexpectedOutcome
        }
        return tag
    }
    func seedRecord(_ title: String, body: String, table: String? = nil) throws -> RecordAggregateSnapshot {
        let draft = try CoreRecordCreateDraft(library: task.library); draft.title = title
        try CoreDocumentOperations.apply(.insertText(.paragraph, text: body, before: nil), to: draft.document)
        if let text = table {
            try CoreDocumentOperations.apply(.insertTable(before: nil), to: draft.document)
            let block = try #require(draft.document.document.blocks.last)
            guard case .table(let table) = block.content else { throw CoreSearchFixtureError.unexpectedOutcome }
            try CoreDocumentOperations.apply(.setCell(block.id, row: table.rows[0].id, column: table.columns[0], text: text), to: draft.document)
        }
        let mutation = try CoreRecordRequests.create(draft, submission: draft.document.prepareSubmission(), at: .now,
            calendar: .current, protection: .ordinary)
        guard case .committed(let receipt) = try task.store.commitRecord(.init(reference: task.request(), mutation: mutation)) else {
            throw CoreSearchFixtureError.unexpectedOutcome
        }
        return receipt.output
    }
    func command(_ text: String) -> Bool { workspace.tasks.commandDraft = text; return workspace.tasks.submitCommand() }
    func settle() async throws {
        for _ in 0..<1000 {
            if search.phase != .searching && !search.isOpening { await Task.yield(); return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw CoreSearchFixtureError.timeout
    }
    func sourceFiles() throws -> [String: Data] {
        var values: [String: Data] = [:]
        for name in ["tasks.sqlite", "tasks.sqlite-wal"] {
            let file = task.root.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: file.path) { values[name] = try Data(contentsOf: file) }
        }
        return values
    }
    func close() { search.clear(); port.releaseAll(); task.close() }

    static func tag(_ name: String, kind: TagMemberKind, object: ObjectRef, in store: TemporaryTaskStore) throws -> (LibraryTag, TagMembership) {
        func request() -> CommitRequestRef { .init(library: object.library, invocation: .fresh(), request: .fresh()) }
        let tag = try LibraryTag(reference: .init(object: .init(library: object.library, object: .fresh()), revision: .fresh()), name: name)
        guard case .committed = try store.commitTag(.init(reference: request(), mutation: .create(tag))) else {
            throw CoreSearchFixtureError.unexpectedOutcome
        }
        let edge = TagMembership(tag: tag.reference.object, member: .init(object: object, kind: kind), id: .fresh(),
            revision: .fresh(), isLinked: true)
        guard case .committed = try store.commitTag(.init(reference: request(),
            mutation: .membership(.init(tag: tag.reference, expectedRevision: nil, proposed: edge)))) else {
            throw CoreSearchFixtureError.unexpectedOutcome
        }
        return (tag, edge)
    }
}

enum CoreSearchFixtureError: Error { case timeout, unexpectedOutcome }

final class CoreSearchBarrier: @unchecked Sendable {
    private let condition = NSCondition()
    private var arrived = false
    private var released = false
    func pause() {
        condition.lock(); arrived = true; condition.broadcast()
        while !released { condition.wait() }
        condition.unlock()
    }
    func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock() }
    private var hasArrived: Bool { condition.lock(); defer { condition.unlock() }; return arrived }
    @MainActor func wait() async throws {
        for _ in 0..<1000 {
            if hasArrived { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw CoreSearchFixtureError.timeout
    }
}

/// 屏障在真实读取返回后阻塞，故意允许取消后的旧值晚到，独立验证宿主发布门禁。
final class CoreSearchBarrierPort: ContentSearchPort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var searches: [String: CoreSearchBarrier] = [:]
    private var openings: [ObjectRef: CoreSearchBarrier] = [:]
    private var barriers: [CoreSearchBarrier] = []
    private var mainReads = 0
    private var requests: [ContentSearchRequest] = []
    private var budget: ContentSearchBudget?
    var mainThreadReads: Int { lock.lock(); defer { lock.unlock() }; return mainReads }
    var recordedRequests: [ContentSearchRequest] { lock.lock(); defer { lock.unlock() }; return requests }
    init(_ store: TemporaryTaskStore) { self.store = store }
    func useBudget(_ value: ContentSearchBudget) { lock.withLock { budget = value } }
    func holdSearch(_ text: String) -> CoreSearchBarrier {
        lock.lock(); defer { lock.unlock() }
        let barrier = CoreSearchBarrier(); searches[text] = barrier; barriers.append(barrier); return barrier
    }
    func holdOpen(_ object: ObjectRef) -> CoreSearchBarrier {
        lock.lock(); defer { lock.unlock() }
        let barrier = CoreSearchBarrier(); openings[object] = barrier; barriers.append(barrier); return barrier
    }
    func releaseAll() { lock.lock(); let values = barriers; lock.unlock(); values.forEach { $0.release() } }
    func search(_ request: ContentSearchRequest, cancellation: ContentSearchCancellation) throws -> ContentSearchSnapshot {
        lock.lock(); requests.append(request); if Thread.isMainThread { mainReads += 1 }
        let barrier = searches.removeValue(forKey: request.query.text)
        let query = budget.map { ContentSearchRequest(query: request.query, budget: $0) } ?? request
        lock.unlock()
        let value = try store.search(query, cancellation: cancellation)
        barrier?.pause(); return value
    }
    func openSearchHit(_ snapshot: ContentSearchSnapshot, object: ObjectRef,
                       location: ContentSearchLocation) throws -> ContentSearchOpened {
        lock.lock(); if Thread.isMainThread { mainReads += 1 }
        let barrier = openings.removeValue(forKey: object); lock.unlock()
        let value = try store.openSearchHit(snapshot, object: object, location: location)
        barrier?.pause(); return value
    }
    func searchPage(_ snapshot: ContentSearchSnapshot, after cursor: ContentSearchCursor, limit: Int) throws -> ContentSearchPage {
        try store.searchPage(snapshot, after: cursor, limit: limit)
    }
    func verifySearchHit(_ snapshot: ContentSearchSnapshot, object: ObjectRef, location: ContentSearchLocation) throws {
        try store.verifySearchHit(snapshot, object: object, location: location)
    }
}
