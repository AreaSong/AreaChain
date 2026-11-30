import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

@MainActor
final class CoreBookmarkArchiveReader {
    let snapshot: BookmarkOfflineSnapshot
    let editor: CoreDocumentEditorSession
    var id: UUID { editor.id }

    init(_ snapshot: BookmarkOfflineSnapshot, position: BodyLocation.Position) {
        self.snapshot = snapshot
        editor = .init(snapshot.document)
        editor.location = position
    }
}

enum CoreBookmarkArchiveWriteStage: Equatable, Sendable { case preparation, publication }
typealias CoreBookmarkArchiveWriteObservation = @Sendable (CoreBookmarkArchiveWriteStage) throws -> Void

@MainActor @Observable final class CoreBookmarkArchiveSession {
    private var port: any BookmarkOfflinePersistencePort
    private var resources: any ResourcePersistencePort
    private let client: CoreBookmarkHTTP?
    private let buffer: CoreCommandBuffer
    private let clock: @Sendable () -> Date
    private let observeWrite: CoreBookmarkArchiveWriteObservation?
    private(set) var isRetired = false
    var canFetch: Bool { !isRetired && client != nil }
    private(set) var work: Task<Void, Never>?
    private(set) var stoppable: CommitRequestRef?
    private(set) var reader: CoreBookmarkArchiveReader?
    private(set) var versions: [BookmarkOfflineSnapshot] = []
    private(set) var pending: [CommitRequestRef] = []
    private var unconfirmed: [CommitRequestRef: PersistenceUncertain] = [:]
    var hasUnconfirmed: Bool { !unconfirmed.isEmpty }
    private(set) var owner: ObjectRef?
    private(set) var next: ContentRevision?
    private(set) var messageKey = "bookmarks.offline.ready"
    var onFeedback: ((String) -> Void)?
    var onConfirmedContentChange: (() -> Void)?

    init(port: any BookmarkOfflinePersistencePort, resources: any ResourcePersistencePort, client: CoreBookmarkHTTP?,
         buffer: CoreCommandBuffer, clock: @escaping @Sendable () -> Date = { .now },
         observeWrite: CoreBookmarkArchiveWriteObservation? = nil) {
        self.port = port
        self.resources = resources
        self.client = client
        self.buffer = buffer
        self.clock = clock
        self.observeWrite = observeWrite
    }

    func retire() {
        isRetired = true
        reader = nil
        onFeedback = nil
        onConfirmedContentChange = nil
    }

    func acceptsReader(_ id: UUID) -> Bool { !isRetired && reader?.id == id }

    func replacePorts(_ archives: any BookmarkOfflinePersistencePort, resources: any ResourcePersistencePort) {
        guard !isRetired, work == nil, !hasUnconfirmed else { return }
        port = archives
        self.resources = resources
        reader = nil
        owner = nil
        versions = []
        next = nil
        pending = []
    }

    func list(_ object: ObjectRef, more: Bool = false) throws {
        guard !isRetired else { throw BookmarkOfflineError.invalidRequest }
        let after = more && object == owner ? next : nil
        if more && after == nil { throw BookmarkOfflineError.invalidRequest }
        let page = try port.listBookmarkOffline(object, limit: 50, after: after)
        let requests = try port.bookmarkOfflineRequests(for: object)
        guard page.versions.count <= 50, page.versions.allSatisfy({ $0.version.object == object }),
              Set(page.versions.map(\.version)).count == page.versions.count,
              requests.allSatisfy({ $0.library == object.library }), Set(requests).count == requests.count,
              page.next == nil || (page.versions.count == 50 && page.next == page.versions.last?.version.contentRevision) else {
            throw BookmarkOfflineError.invalidSnapshot
        }
        let existing = more ? Set(versions.map(\.version)) : []
        guard existing.isDisjoint(with: page.versions.map(\.version)) else { throw BookmarkOfflineError.invalidSnapshot }
        owner = object
        versions = more ? versions + page.versions : page.versions
        next = page.next
        pending = Array(Set(requests).union(unconfirmed.filter { $0.value.intent.source.reference.object == object }.keys))
            .sorted { $0.request.rawValue.uuidString < $1.request.rawValue.uuidString }
    }

    func newest(_ object: ObjectRef) throws -> ContentVersionRef {
        guard !isRetired else { throw BookmarkOfflineError.invalidRequest }
        let page = try port.listBookmarkOffline(object, limit: 1, after: nil)
        guard page.versions.count == 1, let value = page.versions.first?.version, value.object == object else {
            throw DocumentObjectReadError.versionUnavailable
        }
        return value
    }

    func originalRequest(_ version: ContentVersionRef) throws -> CommitRequestRef {
        guard !isRetired else { throw BookmarkOfflineError.invalidRequest }
        guard let reference = try port.requestForBookmarkOfflineVersion(version), reference.library == version.object.library else {
            throw BookmarkOfflineError.invalidRequest
        }
        return reference
    }

    func open(_ object: ObjectRef, revision: ContentRevision?, position: BodyLocation.Position = .object) throws {
        guard !isRetired else { throw BookmarkOfflineError.invalidRequest }
        let snapshot: BookmarkOfflineSnapshot?
        if let revision { snapshot = try port.readBookmarkOffline(.init(object: object, contentRevision: revision)) }
        else { snapshot = try port.listBookmarkOffline(object, limit: 1, after: nil).versions.first }
        guard let snapshot, snapshot.version.object == object, revision == nil || revision == snapshot.version.contentRevision else {
            throw BookmarkOfflineError.invalidSnapshot
        }
        try show(snapshot, position: position)
    }

    func show(_ snapshot: BookmarkOfflineSnapshot, position: BodyLocation.Position) throws {
        guard !isRetired else { throw BookmarkOfflineError.invalidRequest }
        guard snapshot.document.contains(.init(owner: snapshot.version.object, position: position)) else {
            throw DocumentObjectReadError.missingLocation
        }
        reader = .init(snapshot, position: position)
    }

    func closeReader() { reader = nil }

    func fetch(_ source: BookmarkSnapshot, command: CoreCommandSubmission?) throws {
        guard work == nil, let client else { throw BookmarkOfflineError.invalidRequest }
        try check(command)
        let object = source.reference.object, reference = CommitRequestRef(library: object.library, invocation: .fresh(), request: .fresh())
        let intent = try BookmarkOfflineIntent(request: reference, source: source, version: .init(object: object, contentRevision: .fresh()))
        let resources = resources, port = port, observeWrite = observeWrite
        let builder = CoreBookmarkArchiveBuilder(client: client, stageResource: { try resources.stageResource($0) }, clock: clock)
        let deadline = ContinuousClock().now.advanced(by: CoreBookmarkOfflineBudget.time)
        stoppable = reference
        start(reference: reference, command: command, owner: object) { [weak self] in
            try CoreBookmarkOfflineBudget.check(deadline)
            try Self.confirmJournal(.awaitingContent(intent), failure: .beginning(intent)) { try port.beginBookmarkOffline(intent) }
            let prepared = try await builder.prepare(intent, deadline: deadline)
            try CoreBookmarkOfflineBudget.check(deadline)
            try Self.confirmJournal(.prepared(prepared), failure: .preparing(prepared)) { try port.prepareBookmarkOffline(prepared) }
            try Self.observeConfirmedWrite(.preparation, failure: .preparing(prepared), observer: observeWrite)
            try CoreBookmarkOfflineBudget.check(deadline)
            guard let self else { throw CancellationError() }
            try await self.beginPublication(reference, deadline: deadline)
            return try Self.publish(prepared, using: port, observeWrite: observeWrite)
        }
    }

    func stop(_ reference: CommitRequestRef, command: CoreCommandSubmission?) throws {
        try check(command)
        guard stoppable == reference, let work else { throw BookmarkOfflineError.invalidRequest }
        stoppable = nil
        work.cancel()
        feedback("bookmarks.offline.stopping")
    }

    // 从这一步开始只核对数据库发布事实，不主动取消已经获准启动的事务。
    private func beginPublication(_ reference: CommitRequestRef, deadline: ContinuousClock.Instant) throws {
        try CoreBookmarkOfflineBudget.check(deadline)
        guard stoppable == reference, work?.isCancelled == false else { throw CancellationError() }
        stoppable = nil
    }

    func recover(_ ref: CommitRequestRef, retry: Bool, version: ContentVersionRef? = nil, command: CoreCommandSubmission?) throws {
        guard work == nil else { throw BookmarkOfflineError.invalidRequest }
        try check(command)
        let port = port, uncertainty = unconfirmed[ref], observeWrite = observeWrite
        start(reference: ref, command: command, owner: owner) { [weak self] in
            let journal = try port.readBookmarkOfflineJournal(ref)
            guard uncertainty.map({ $0.accepts(journal) }) ?? true else { throw BookmarkOfflineError.invalidRequest }
            switch journal {
            case .published(let prepared, _):
                guard prepared.intent.request == ref, version == nil || version == prepared.snapshot.version else {
                    throw BookmarkOfflineError.invalidRequest
                }
                return .init(snapshot: prepared.snapshot, message: "bookmarks.offline.verified")
            case .prepared(let prepared):
                guard prepared.intent.request == ref, version == nil else { throw BookmarkOfflineError.invalidRequest }
                if retry {
                    guard let self else { throw CancellationError() }
                    try await self.check(command)
                    try Task.checkCancellation()
                    return try Self.publish(prepared, using: port, observeWrite: observeWrite)
                }
                return .init(snapshot: nil, message: "bookmarks.offline.prepared")
            case .awaitingContent(let intent):
                guard intent.request == ref, version == nil else { throw BookmarkOfflineError.invalidRequest }
                return .init(snapshot: nil, message: "bookmarks.offline.notPrepared", acknowledges: false)
            case nil:
                guard version == nil else { throw BookmarkOfflineError.invalidRequest }
                return .init(snapshot: nil, message: "bookmarks.offline.notPrepared", acknowledges: false)
            }
        }
    }

    func image(_ reference: ContentVersionRef, readerID: UUID? = nil) async throws -> CoreResourceVisual {
        guard !isRetired, readerID.map(acceptsReader) ?? true else { throw BookmarkOfflineError.invalidRequest }
        let visual = try await CoreBookmarkArchiveImages.shared.image(reference, using: resources)
        guard !isRetired, readerID.map(acceptsReader) ?? true else { throw BookmarkOfflineError.invalidRequest }
        return visual
    }

    private enum PersistenceUncertain: Error {
        case beginning(BookmarkOfflineIntent)
        case preparing(BookmarkOfflinePreparation)
        case publishing(BookmarkOfflinePreparation)

        var intent: BookmarkOfflineIntent {
            switch self {
            case .beginning(let intent): intent
            case .preparing(let preparation), .publishing(let preparation): preparation.intent
            }
        }

        func accepts(_ journal: BookmarkOfflineJournal?) -> Bool {
            switch journal {
            case nil:
                if case .beginning = self { return true }
                return false
            case .awaitingContent(let saved):
                if case .publishing = self { return false }
                return saved == intent
            case .prepared(let saved), .published(let saved, _):
                switch self {
                case .beginning(let intent): return saved.intent == intent
                case .preparing(let expected), .publishing(let expected): return saved == expected
                }
            }
        }
    }

    private struct Completion: Sendable {
        let snapshot: BookmarkOfflineSnapshot?
        let message: String
        let acknowledges: Bool

        init(snapshot: BookmarkOfflineSnapshot?, message: String, acknowledges: Bool = true) {
            self.snapshot = snapshot
            self.message = message
            self.acknowledges = acknowledges
        }
    }

    nonisolated private static func confirmJournal(
        _ expected: BookmarkOfflineJournal, failure: PersistenceUncertain, operation: () throws -> BookmarkOfflineJournal
    ) throws {
        let observed: BookmarkOfflineJournal
        do { observed = try operation() }
        catch let error as BookmarkOfflineError { throw error }
        catch { throw failure }
        guard observed == expected else { throw failure }
    }

    nonisolated private static func observeConfirmedWrite(
        _ stage: CoreBookmarkArchiveWriteStage, failure: PersistenceUncertain, observer: CoreBookmarkArchiveWriteObservation?
    ) throws {
        do { try observer?(stage) }
        catch { throw failure }
    }

    nonisolated private static func publish(
        _ prepared: BookmarkOfflinePreparation, using port: any BookmarkOfflinePersistencePort, observeWrite: CoreBookmarkArchiveWriteObservation?
    ) throws -> Completion {
        let ref = prepared.intent.request
        let outcome: CommitOutcome<BookmarkOfflineSnapshot>
        do { outcome = try port.publishBookmarkOffline(ref) }
        catch let error as BookmarkOfflineError { throw error }
        catch { throw PersistenceUncertain.publishing(prepared) }
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == ref && receipt.output == prepared.snapshot else {
                throw PersistenceUncertain.publishing(prepared)
            }
            if case .committed = outcome {
                try observeConfirmedWrite(.publication, failure: .publishing(prepared), observer: observeWrite)
            }
            return .init(snapshot: receipt.output, message: receipt.output.isPartial ? "bookmarks.offline.partial" : "bookmarks.offline.saved")
        case .rejected(.expectedStateMismatch): throw BookmarkOfflineError.staleBookmark
        case .indeterminate: throw PersistenceUncertain.publishing(prepared)
        default: throw CoreBookmarkFetchError.unavailable
        }
    }

    private func check(_ command: CoreCommandSubmission?) throws {
        guard !isRetired else { throw BookmarkOfflineError.invalidRequest }
        if let command, !buffer.matches(command) { throw BookmarkOfflineError.invalidRequest }
    }

    private func start(reference: CommitRequestRef, command: CoreCommandSubmission?, owner: ObjectRef?,
                       perform: @escaping @Sendable () async throws -> Completion) {
        work = Task {
            defer {
                self.work = nil
                if self.stoppable == reference { self.stoppable = nil }
            }
            do {
                try self.check(command)
                try Task.checkCancellation()
                let reading = Task.detached(operation: perform)
                let result = try await withTaskCancellationHandler {
                    try await reading.value
                } onCancel: {
                    reading.cancel()
                }
                self.unconfirmed[reference] = nil
                if result.snapshot != nil { self.onConfirmedContentChange?() }
                if let command, result.acknowledges { self.buffer.acknowledge(command) }
                if let object = result.snapshot?.version.object, self.owner == object {
                    do { try self.list(object) }
                    catch { self.feedback("bookmarks.offline.savedRefreshFailed"); return }
                }
                self.feedback(result.message)
            } catch {
                if let unknown = error as? PersistenceUncertain {
                    self.unconfirmed[reference] = unknown
                    if self.owner == unknown.intent.source.reference.object, !self.pending.contains(reference) { self.pending.append(reference) }
                }
                if let owner, self.owner == owner { try? self.list(owner) }
                self.feedback(Self.failure(error))
            }
        }
        feedback("bookmarks.offline.processing")
    }

    private func feedback(_ key: String) {
        messageKey = key
        onFeedback?(key)
    }

    private static func failure(_ error: Error) -> String {
        switch error {
        case is PersistenceUncertain: "bookmarks.offline.uncertain"
        case is CancellationError: "bookmarks.offline.stopped"
        case CoreBookmarkFetchError.unregisteredFixture, CoreBookmarkFetchError.unavailable: "bookmarks.offline.unavailable"
        case BookmarkOfflineError.noReadableBody: "bookmarks.offline.noBody"
        case BookmarkOfflineError.staleBookmark: "bookmarks.offline.stale"
        case BookmarkOfflineError.missingPreparation: "bookmarks.offline.notPrepared"
        case CoreBookmarkFetchError.deniedAddress, CoreBookmarkFetchError.invalidAddress: "bookmarks.offline.denied"
        case CoreBookmarkFetchError.tooLarge, CoreBookmarkFetchError.timedOut, BookmarkOfflineError.budgetExceeded: "bookmarks.offline.limit"
        case CoreBookmarkFetchError.unsupportedResponse, BookmarkOfflineError.unsupportedResponse: "bookmarks.offline.unsupported"
        default: "bookmarks.offline.uncertain"
        }
    }
}

/// 原生缩略图一次只解码一张，离开阅读页后排队的任务先检查取消。
private actor CoreBookmarkArchiveImages {
    static let shared = CoreBookmarkArchiveImages()

    func image(_ reference: ContentVersionRef, using resources: any ResourcePersistencePort) throws -> CoreResourceVisual {
        try Task.checkCancellation()
        let input = try resources.openResourceVersion(reference, maximumByteCount: CoreBookmarkOfflineBudget.image)
        guard input.content.reference == reference, (1...CoreBookmarkOfflineBudget.image).contains(input.content.byteCount),
              input.source.byteCount == input.content.byteCount, let resource = try resources.readResource(reference.object),
              resource.metadata.reference.object == reference.object, resource.metadata.protection == .ordinary else {
            throw BookmarkOfflineError.unavailableImage
        }
        var content = Data()
        while content.count < input.content.byteCount {
            try Task.checkCancellation()
            let length = min(ResourceVersionRead.maximumReadByteCount, input.content.byteCount - content.count)
            let part = try input.source.read(offset: content.count, maximumByteCount: length)
            guard !part.isEmpty, part.count <= length else { throw BookmarkOfflineError.unavailableImage }
            content.append(part)
        }
        let visual = try CoreResourcePreviewDecoder(maximumDimension: 512).decode(.init(snapshot: resource, content: input.content, bytes: content))
        guard case .image(let image) = visual, image.height > 0, image.bytesPerRow <= (2 * 1024 * 1024) / image.height else {
            throw BookmarkOfflineError.unavailableImage
        }
        return visual
    }
}
