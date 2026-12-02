import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

enum CoreSearchPhase: Equatable {
    case idle, searching, results, empty, partial, cancelled, stale, unavailableTag, failed
    var messageKey: String {
        switch self {
        case .idle: "content.search.ready"
        case .searching: "content.search.running"
        case .results: "content.search.results"
        case .empty: "content.search.empty"
        case .partial: "content.search.partial"
        case .cancelled: "content.search.cancelled"
        case .stale: "content.search.stale"
        case .unavailableTag: "content.search.unavailableTag"
        case .failed: "content.search.failed"
        }
    }
}

struct CoreSearchSource: Equatable {
    let session: UUID
    let context: UUID
    let snapshot: UUID?
}

/// 资料库查询结果只由当前代次发布；数据库读取留在可取消的detached工作中。
@MainActor @Observable
final class CoreSearchSession {
    private var port: any ContentSearchPort
    private var objects: any DocumentObjectPersistencePort
    private(set) var library: LibraryID
    private(set) var portGeneration = UUID()
    private(set) var phase: CoreSearchPhase = .idle
    private(set) var snapshot: ContentSearchSnapshot?
    private(set) var items: [ContentSearchHit] = []
    private(set) var next: ContentSearchCursor?
    private(set) var query: ContentSearchQuery?
    private(set) var presentationGeneration = UUID()
    private(set) var isPresented = false {
        didSet { if oldValue != isPresented { presentationGeneration = UUID() } }
    }
    private(set) var isOpening = false
    private var context = UUID()
    private let identity = UUID()
    var source: CoreSearchSource { .init(session: identity, context: context, snapshot: snapshot?.id) }
    func dismissResultsForNavigation() { isPresented = false }
    func accepts(_ source: CoreSearchSource?) -> Bool { source == nil || source == self.source }
    private var generation = UUID()
    var operationID: UUID { generation }
    private(set) var completedOperation: UUID?
    private var cancellation: ContentSearchCancellation?
    @ObservationIgnored private var work: Task<Void, Never>?
    var pendingOperation: Task<Void, Never>? { work }
    @ObservationIgnored var onOpen: (@MainActor (ContentSearchOpened, [RelationRef]) async throws -> Void)?
    @ObservationIgnored var awaitFilteredOpen: ((ContentSearchHit) async throws -> Void)?
    let settle: Duration
    let pageSize: Int
    let budget: ContentSearchBudget

    init(port: any ContentSearchPort, objects: any DocumentObjectPersistencePort, library: LibraryID,
         settle: Duration = .milliseconds(120), pageSize: Int = 50, budget: ContentSearchBudget = .init()) {
        self.port = port; self.objects = objects; self.library = library
        self.settle = settle; self.pageSize = pageSize; self.budget = budget
    }

    @discardableResult func search(_ text: String, localeIdentifier: String, immediately: Bool = false) -> Task<Void, Never>? {
        search(.init(library: library, text: text, localeIdentifier: localeIdentifier), immediately: immediately)
    }

    @discardableResult func search(_ criteria: ContentSearchQuery, immediately: Bool = false) -> Task<Void, Never>? {
        stopWork(); context = UUID()
        guard criteria.library == library, criteria.hasConditions else { clear(); return nil }
        let request = ContentSearchRequest(query: criteria, budget: budget)
        query = request.query; snapshot = nil; items = []; next = nil
        isPresented = true; phase = .searching
        let job = generation, port = self.port, delay = immediately ? Duration.zero : settle
        let cancellation = ContentSearchCancellation(); self.cancellation = cancellation
        let task = Task { [weak self] in
            do {
                let value = try await Self.read(request, port: port, delay: delay, cancellation: cancellation)
                guard let self, self.generation == job, self.query == request.query, !Task.isCancelled else { return }
                let page = try value.page(query: request.query, limit: self.pageSize)
                self.snapshot = value; self.items = page.items; self.next = page.next
                self.phase = Self.phase(value)
                if value.status != .cancelled { self.completedOperation = job }
                self.work = nil; self.cancellation = nil
            } catch {
                guard let self, self.generation == job else { return }
                self.phase = Self.failure(error); self.work = nil; self.cancellation = nil
            }
        }
        work = task; return task
    }

    /// 换成命令只隐藏并取消在途读取；已完成的冻结快照供明确的next/open控制动作使用。
    func enterCommand() {
        stopWork(); context = UUID(); isPresented = false
        phase = snapshot.map(Self.phase) ?? .idle
    }

    func clear() {
        stopWork(); context = UUID(); query = nil; snapshot = nil; items = []; next = nil
        isPresented = false; phase = .idle
    }

    @discardableResult func revealResults() -> Bool {
        guard let snapshot, let query, query.library == library, snapshot.query == query else { return false }
        isPresented = true; phase = Self.phase(snapshot); return true
    }

    func cancel() {
        stopWork(); phase = .cancelled; isPresented = query != nil
    }

    func replace(port: any ContentSearchPort, objects: any DocumentObjectPersistencePort, library: LibraryID) {
        clear(); self.port = port; self.objects = objects; self.library = library; portGeneration = UUID()
    }

    func readForPipeline(_ query: ContentSearchQuery, budget: ContentSearchBudget? = nil) async throws -> ContentSearchSnapshot {
        guard query.library == library else { throw ContentSearchError.queryMismatch }
        return try await Self.read(.init(query: query, budget: budget ?? self.budget), port: port,
            delay: .zero, cancellation: ContentSearchCancellation())
    }

    func page(_ snapshot: ContentSearchSnapshot, after cursor: ContentSearchCursor, limit: Int) async throws -> ContentSearchPage {
        let port = self.port
        return try await Task.detached(priority: .userInitiated) { try port.searchPage(snapshot, after: cursor, limit: limit) }.value
    }

    func recheckFilteredHit(_ snapshot: ContentSearchSnapshot, object: ObjectRef) async throws {
        guard snapshot.query.hasFilters else { return }
        guard self.snapshot?.id == snapshot.id, let hit = snapshot.hit(for: object), let location = hit.locations.first else {
            throw ContentSearchError.staleHit
        }
        let port = self.port
        try await Task.detached(priority: .userInitiated) { try port.verifySearchHit(snapshot, object: object, location: location) }.value
        guard !Task.isCancelled, self.snapshot?.id == snapshot.id else { throw ContentSearchError.staleHit }
    }

    private static func read(_ request: ContentSearchRequest, port: any ContentSearchPort, delay: Duration,
                             cancellation: ContentSearchCancellation) async throws -> ContentSearchSnapshot {
        try await Task.sleep(for: delay)
        try Task.checkCancellation()
        let read = Task.detached(priority: .userInitiated) { try port.search(request, cancellation: cancellation) }
        let value = try await withTaskCancellationHandler { try await read.value } onCancel: { cancellation.cancel(); read.cancel() }
        guard value.query == request.query else { throw ContentSearchError.queryMismatch }
        return value
    }

    @discardableResult func loadMore(from source: CoreSearchSource? = nil) -> Task<Void, Never>? {
        guard accepts(source) else { return nil }
        stopWork()
        guard let snapshot, let query, let cursor = next, query.library == library else { phase = .failed; return nil }
        isPresented = true; phase = .searching
        let job = generation, size = pageSize, port = self.port
        let task = Task { [weak self] in
            do {
                let page = try await Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    return try port.searchPage(snapshot, after: cursor, limit: size)
                }.value
                guard let self, self.generation == job, self.query == query, !Task.isCancelled else { return }
                let known = Set(self.items.map { $0.object.object })
                guard page.items.allSatisfy({ !known.contains($0.object.object) }) else { throw ContentSearchError.cursorMismatch }
                self.items += page.items; self.next = page.next; self.phase = Self.phase(snapshot); self.completedOperation = job; self.work = nil
            } catch {
                guard let self, self.generation == job else { return }
                self.phase = Self.failure(error); self.work = nil
            }
        }
        work = task; return task
    }

    @discardableResult func open(_ object: ObjectRef, location: ContentSearchLocation? = nil,
                                from source: CoreSearchSource? = nil,
                                acceptsPresentation: (() -> Bool)? = nil) -> Task<Void, Never>? {
        guard accepts(source) else { return nil }
        stopWork(); isPresented = query != nil
        guard let snapshot, let query, query.library == library, let hit = snapshot.hit(for: object),
              let location = location ?? hit.locations.first else { phase = .failed; return nil }
        do { try LibraryScope(library: library).validate(object) } catch { phase = .failed; return nil }
        isPresented = true; isOpening = true
        let job = generation, port = self.port, objects = self.objects
        let task = Task { [weak self] in
            do {
                let read = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let value = try port.openSearchHit(snapshot, object: object, location: location)
                    let incoming = try hit.kind == .tag ? [] : objects.readBacklinks(to: object)
                    return (value, incoming)
                }
                let (value, incoming) = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() }
                guard let self, self.generation == job, self.query == query, !Task.isCancelled else { return }
                guard acceptsPresentation?() != false else { self.isOpening = false; self.work = nil; return }
                guard value.hit == hit else { throw ContentSearchError.staleHit }
                try await self.onOpen?(value, incoming)
                if snapshot.query.hasFilters { try await self.awaitFilteredOpen?(hit) }
                guard self.generation == job, self.query == query, !Task.isCancelled else { return }
                self.phase = Self.phase(snapshot); self.completedOperation = job; self.isOpening = false; self.work = nil
            } catch {
                guard let self, self.generation == job else { return }
                if acceptsPresentation?() != false { self.phase = Self.failure(error) }
                self.isOpening = false; self.work = nil
            }
        }
        work = task; return task
    }

    private func stopWork() {
        generation = UUID(); completedOperation = nil; cancellation?.cancel(); work?.cancel()
        cancellation = nil; work = nil; isOpening = false
    }

    private static func phase(_ snapshot: ContentSearchSnapshot) -> CoreSearchPhase {
        switch snapshot.status {
        case .complete: snapshot.knownCount == 0 ? .empty : .results
        case .partial: .partial
        case .cancelled: .cancelled
        }
    }
    private static func failure(_ error: Error) -> CoreSearchPhase {
        if error is CancellationError || (error as? ContentSearchError) == .cancelled { return .cancelled }
        if (error as? ContentSearchError) == .staleHit || (error as? ContentSearchError) == .cursorMismatch { return .stale }
        if (error as? ContentSearchError) == .unavailableTag { return .unavailableTag }
        return .failed
    }
}
