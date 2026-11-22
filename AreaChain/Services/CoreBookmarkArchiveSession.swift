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

@MainActor @Observable final class CoreBookmarkArchiveSession {
    private var port: any BookmarkOfflinePersistencePort
    private var resources: any ResourcePersistencePort
    private let client: CoreBookmarkHTTP?
    private let buffer: CoreCommandBuffer
    private let clock: @Sendable () -> Date
    var canFetch: Bool { client != nil }
    private(set) var work: Task<Void, Never>?
    private(set) var stoppable: CommitRequestRef?
    private(set) var reader: CoreBookmarkArchiveReader?
    private(set) var versions: [BookmarkOfflineSnapshot] = []
    private(set) var pending: [CommitRequestRef] = []
    private var unconfirmed: [CommitRequestRef: ObjectRef] = [:]
    var hasUnconfirmed: Bool { !unconfirmed.isEmpty }
    private(set) var owner: ObjectRef?
    private(set) var next: ContentRevision?
    private(set) var messageKey = "bookmarks.offline.ready"
    var onFeedback: ((String) -> Void)?

    init(port: any BookmarkOfflinePersistencePort, resources: any ResourcePersistencePort, client: CoreBookmarkHTTP?,
         buffer: CoreCommandBuffer, clock: @escaping @Sendable () -> Date = { .now }) {
        self.port = port
        self.resources = resources
        self.client = client
        self.buffer = buffer
        self.clock = clock
    }

    func replacePorts(_ archives: any BookmarkOfflinePersistencePort, resources: any ResourcePersistencePort) {
        guard work == nil, !hasUnconfirmed else { return }
        port = archives
        self.resources = resources
        reader = nil
        owner = nil
        versions = []
        next = nil
        pending = []
    }

    func list(_ object: ObjectRef, more: Bool = false) throws {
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
        pending = Array(Set(requests).union(unconfirmed.filter { $0.value == object }.keys))
            .sorted { $0.request.rawValue.uuidString < $1.request.rawValue.uuidString }
    }

    func newest(_ object: ObjectRef) throws -> ContentVersionRef {
        let page = try port.listBookmarkOffline(object, limit: 1, after: nil)
        guard page.versions.count == 1, let value = page.versions.first?.version, value.object == object else {
            throw DocumentObjectReadError.versionUnavailable
        }
        return value
    }

    func originalRequest(_ version: ContentVersionRef) throws -> CommitRequestRef {
        guard let reference = try port.requestForBookmarkOfflineVersion(version), reference.library == version.object.library else {
            throw BookmarkOfflineError.invalidRequest
        }
        return reference
    }

    func open(_ object: ObjectRef, revision: ContentRevision?, position: BodyLocation.Position = .object) throws {
        let snapshot: BookmarkOfflineSnapshot?
        if let revision { snapshot = try port.readBookmarkOffline(.init(object: object, contentRevision: revision)) }
        else { snapshot = try port.listBookmarkOffline(object, limit: 1, after: nil).versions.first }
        guard let snapshot, snapshot.version.object == object, revision == nil || revision == snapshot.version.contentRevision else {
            throw BookmarkOfflineError.invalidSnapshot
        }
        try show(snapshot, position: position)
    }

    func show(_ snapshot: BookmarkOfflineSnapshot, position: BodyLocation.Position) throws {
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
        let resources = resources, port = port
        let builder = CoreBookmarkArchiveBuilder(client: client, stageResource: { try resources.stageResource($0) }, clock: clock)
        let deadline = ContinuousClock().now.advanced(by: CoreBookmarkOfflineBudget.time)
        stoppable = reference
        start(reference: reference, command: command, owner: object) { [weak self] in
            try CoreBookmarkOfflineBudget.check(deadline)
            guard try port.beginBookmarkOffline(intent) == .awaitingContent(intent) else { throw BookmarkOfflineError.invalidRequest }
            let prepared = try await builder.prepare(intent, deadline: deadline)
            try CoreBookmarkOfflineBudget.check(deadline)
            guard try port.prepareBookmarkOffline(prepared) == .prepared(prepared) else { throw BookmarkOfflineError.invalidRequest }
            try CoreBookmarkOfflineBudget.check(deadline)
            guard let self else { throw CancellationError() }
            try await self.beginPublication(reference, deadline: deadline)
            return try Self.publish(prepared, using: port)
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
        let port = port
        start(reference: ref, command: command, owner: owner) { [weak self] in
            switch try port.readBookmarkOfflineJournal(ref) {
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
                    return try Self.publish(prepared, using: port)
                }
                return .init(snapshot: nil, message: "bookmarks.offline.prepared")
            case .awaitingContent, nil: throw BookmarkOfflineError.missingPreparation
            }
        }
    }

    func image(_ reference: ContentVersionRef) async throws -> CoreResourceVisual {
        try await CoreBookmarkArchiveImages.shared.image(reference, using: resources)
    }

    private enum CoreBookmarkPublicationUnknown: Error { case indeterminate(ObjectRef) }

    private struct Completion: Sendable {
        let snapshot: BookmarkOfflineSnapshot?
        let message: String
    }

    nonisolated private static func publish(_ prepared: BookmarkOfflinePreparation, using port: any BookmarkOfflinePersistencePort) throws -> Completion {
        let ref = prepared.intent.request
        let outcome = try port.publishBookmarkOffline(ref)
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == ref && receipt.output == prepared.snapshot else { throw CoreBookmarkFetchError.unavailable }
            return .init(snapshot: receipt.output, message: receipt.output.isPartial ? "bookmarks.offline.partial" : "bookmarks.offline.saved")
        case .rejected(.expectedStateMismatch): throw BookmarkOfflineError.staleBookmark
        case .indeterminate: throw CoreBookmarkPublicationUnknown.indeterminate(prepared.snapshot.version.object)
        default: throw CoreBookmarkFetchError.unavailable
        }
    }

    private func check(_ command: CoreCommandSubmission?) throws {
        if let command, !buffer.matches(command) { throw BookmarkOfflineError.invalidRequest }
    }

    private func start(reference: CommitRequestRef, command: CoreCommandSubmission?, owner: ObjectRef?,
                       perform: @escaping @Sendable () async throws -> Completion) {
        feedback("bookmarks.offline.processing")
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
                if let command { self.buffer.acknowledge(command) }
                if let object = result.snapshot?.version.object, self.owner == object {
                    do { try self.list(object) }
                    catch { self.feedback("bookmarks.offline.savedRefreshFailed"); return }
                }
                self.feedback(result.message)
            } catch {
                if let unknown = error as? CoreBookmarkPublicationUnknown, case .indeterminate(let object) = unknown {
                    self.unconfirmed[reference] = object
                    if self.owner == object, !self.pending.contains(reference) { self.pending.append(reference) }
                }
                if let owner, self.owner == owner { try? self.list(owner) }
                self.feedback(Self.failure(error))
            }
        }
    }

    private func feedback(_ key: String) {
        messageKey = key
        onFeedback?(key)
    }

    private static func failure(_ error: Error) -> String {
        switch error {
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
