import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCollectionsSessionTests {
    @Test func mixedMembersPreserveOrderIdentityAndCurrentVersusFixedThenNormalReopen() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let resource = try await f.seedMixed()
        let object = try await f.create("Mixed collection / 集合")
        try await f.command("/collection add \"Mixed collection / 集合\" --kind task --member \"Collection task\"")
        let record = try f.base.task.store.readRecordTarget(.name("Collection record"))
        #expect(!f.workspace.invokeCollection(.add, input: .init(target: .reference(object), memberTarget: .record(record.metadata.reference.object))))
        await f.collections.work?.value
        try await f.command("/collection add \"Mixed collection / 集合\" --kind resource --member \"Collection resource\"")
        let original = try #require(f.collections.items.first)
        try await f.command("/collection add \"Mixed collection / 集合\" --kind resource --member \"Collection resource\"")
        let duplicate = try #require(f.collections.items.first)
        #expect(duplicate == original && duplicate.members.map(\.id) == original.members.map(\.id))
        #expect(duplicate.reference.revision == original.reference.revision && duplicate.modifiedAt == original.modifiedAt)
        try await f.command("/collection add \"Mixed collection / 集合\" --kind resource --member \"Collection resource\" --version \(resource.content.reference.contentRevision.rawValue.uuidString)")
        let replacement = try f.replaceResource(resource, bytes: Data("new current bytes".utf8))
        try await f.command("/collection add \"Mixed collection / 集合\" --kind resource --member \"Collection resource\" --version \(replacement.content.reference.contentRevision.rawValue.uuidString)")
        let saved = try #require(f.collections.items.first)
        #expect(saved.members.count == 5)
        #expect(saved.members[2].target == .resource(.current(resource.metadata.reference.object)))
        #expect(saved.members[3].target == .resource(.fixed(resource.content.reference)))
        #expect(saved.members[4].target == .resource(.fixed(replacement.content.reference)))
        #expect(try f.base.task.store.openResource(saved.members[2].target.reference).bytes == Data("new current bytes".utf8))
        #expect(try f.base.task.store.openResource(saved.members[3].target.reference).bytes == Data("original collection bytes".utf8))
        #expect(!f.workspace.invokeCollection(.openMember, input: .init(target: .reference(object), member: saved.members[1].id)))
        await f.collections.work?.value
        #expect(f.base.records.activeDraft?.baseline.metadata.reference.object == record.metadata.reference.object)
        f.base.records.activeDraft?.title = "Edited original record"
        let recordDraft = try #require(f.base.records.activeDraft)
        #expect(f.base.records.save(recordDraft))
        #expect(try f.base.task.store.readRecord(record.metadata.reference.object)?.metadata.title == "Edited original record")
        #expect(f.workspace.referenceDisplayTitle(record.metadata.reference.object, refresh: true) == "Edited original record")
        #expect(!f.workspace.invokeCollection(.move, input: .init(target: .reference(object), member: saved.members[4].id, position: 1)))
        await f.collections.work?.value
        let moved = try #require(f.collections.items.first)
        #expect(moved.members.map(\.id) == [saved.members[4].id] + saved.members.dropLast().map(\.id))
        try f.base.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library)); defer { try? reopened.close() }
        let fresh = CoreCollectionsSession(port: reopened, library: f.base.task.library, commandBuffer: .init())
        try fresh.reload(); await fresh.work?.value
        #expect(fresh.items == [moved] && fresh.canClose)
        #expect(try reopened.openResource(.fixed(resource.content.reference)).bytes == Data("original collection bytes".utf8))
    }
    @Test func deletingCollectionKeepsMembersAndReplayingOldCreateNeverReopensOrReplacesIt() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let resource = try await f.seedMixed(), object = try await f.create("Delete collection")
        try await f.command("/collection add \"Delete collection\" --kind resource --member \"Collection resource\"")
        let before = try #require(f.collections.items.first), firstRequest = try #require(f.port.requests.first)
        try await f.command("/collection delete \"Delete collection\"")
        #expect(f.collections.items.isEmpty && f.collections.editing == nil)
        let storedTombstone = try f.base.task.store.readCollection(object)
        let tombstone = try #require(storedTombstone)
        #expect(tombstone.isDeleted && tombstone.members == before.members)
        try f.collections.recover(firstRequest.reference, retry: true); await f.collections.work?.value
        #expect(f.collections.items.isEmpty && f.collections.editing == nil)
        #expect(try f.base.task.store.readCollection(object) == tombstone)
        #expect(try f.base.task.store.readResource(resource.metadata.reference.object) != nil)
        #expect(try f.base.task.store.readRecordTarget(.name("Collection record")).metadata.title == "Collection record")
        #expect(try f.base.task.store.readTarget(.name("Collection task")).definition.title == "Collection task")
        f.port.page = .init(items: [before], next: nil)
        let command = "/collection list"; f.base.task.session.commandBuffer.text = command
        #expect(!f.workspace.submit(command)); await f.collections.work?.value
        #expect(f.collections.items.isEmpty && f.base.task.session.commandBuffer.text == command)
        try f.base.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: f.base.task.root, scope: .init(library: f.base.task.library)); defer { try? reopened.close() }
        #expect(try reopened.listCollections(limit: 10).items.isEmpty)
        #expect(try reopened.readCollection(object) == tombstone)
    }
    @Test func movingAnUnknownMemberInAnEmptyCollectionPreservesInputAndDoesNotCommit() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let object = try await f.create("Empty collection")
        let original = try #require(f.collections.items.first)
        let originalRequests = f.port.requests
        #expect(original.members.isEmpty)
        let command = "/collection move \"Empty collection\" --member \(UUID().uuidString) --position 1"
        f.base.task.session.commandBuffer.text = command
        #expect(!f.workspace.submit(command))
        let work = try #require(f.collections.work)
        await work.value
        #expect(f.collections.messageKey == "collections.failed")
        #expect(f.base.task.session.commandBuffer.text == command)
        #expect(f.port.requests == originalRequests && f.collections.pendingReferences.isEmpty)
        #expect(try f.base.task.store.readCollection(object) == original)
    }
    @Test(arguments: [CollectionAppFaultPort.Mode.lostReply, .wrongReceiptRef, .wrongReceiptOutput, .wrongIndeterminate])
    func originalUnknownRequestRecoversWithoutReplacingLaterInputOrDuplicatingTheObject(mode: CollectionAppFaultPort.Mode) async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }; f.port.mode = mode
        let command = "/collection create --title \"Frozen collection\""; f.base.task.session.commandBuffer.text = command
        #expect(!f.workspace.submit(command)); f.base.task.session.commandBuffer.text = "later user input"
        await f.collections.work?.value
        let ref = try #require(f.collections.pendingReferences.first), request = try #require(f.port.requests.first)
        #expect(!f.collections.canClose && f.collections.items.isEmpty && request.reference == ref)
        #expect(throws: CoreCollectionFailure.unresolved) { try f.collections.replacePort(f.base.task.store) }
        f.port.mode = .normal
        try f.collections.recover(ref, retry: true); await f.collections.work?.value
        #expect(f.collections.pendingReferences.isEmpty && f.collections.items.count == 1)
        #expect(f.base.task.session.commandBuffer.text == "later user input")
        #expect(f.port.requests.allSatisfy { $0 == request })
        #expect(try f.base.task.store.listCollections(limit: 10).items.count == 1)
    }
    @Test func wrongPagesAndSameVersionMutationDoNotPolluteRowsCursorOrAcknowledgeCommand() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        _ = try await f.create("Page original")
        let original = try #require(f.collections.items.first)
        let changed = try CollectionSnapshot(reference: original.reference, title: "foreign same revision",
            createdAt: original.createdAt, modifiedAt: original.modifiedAt, members: original.members)
        let foreign = try CollectionSnapshot(reference: .init(object: .init(library: .fresh(), object: .fresh()), revision: .fresh()),
            title: "foreign library", createdAt: original.createdAt, modifiedAt: original.modifiedAt, members: [])
        for page in [CollectionPage(items: [changed], next: nil), .init(items: [original, original], next: nil),
                     .init(items: [foreign], next: nil), .init(items: [], next: .fresh())] {
            f.port.page = page; let command = "/collection list"; f.base.task.session.commandBuffer.text = command
            #expect(!f.workspace.submit(command)); await f.collections.work?.value
            #expect(f.collections.items == [original] && f.collections.next == nil)
            #expect(f.base.task.session.commandBuffer.text == command)
        }
        f.port.page = nil
        try await f.command("/collection rename \"Page original\" --title \"Current title\"")
        let current = try #require(f.collections.items.first)
        let first = try #require(f.port.requests.first)
        try f.collections.recover(first.reference, retry: true); await f.collections.work?.value
        #expect(f.collections.items == [current] && f.collections.activeDraft?.title == current.title)
    }
}

@MainActor final class CollectionsAppFixture {
    let base: CoreResourceWorkspaceFixture
    let collections: CoreCollectionsSession
    let port: CollectionAppFaultPort
    var workspace: CoreWorkspaceSession { base.workspace }
    init() throws {
        base = try CoreResourceWorkspaceFixture(); port = CollectionAppFaultPort(base.task.store)
        collections = .init(port: port, library: base.task.library, commandBuffer: base.task.session.commandBuffer)
        base.workspace.installCollections(collections)
    }
    func close() { base.close() }
    func command(_ source: String) async throws {
        base.task.session.commandBuffer.text = source; #expect(!workspace.submit(source)); await collections.work?.value
        #expect(base.task.session.commandBuffer.text.isEmpty)
    }
    func create(_ title: String) async throws -> ObjectRef {
        try await command("/collection create --title \"\(title)\"")
        return try #require(collections.items.first(where: { $0.title.utf8.elementsEqual(title.utf8) })?.reference.object)
    }
    func seedMixed() async throws -> ResourceSnapshot {
        #expect(workspace.submit("/task create --title \"Collection task\""))
        #expect(workspace.submit("/record create \"Original record body\" --title \"Collection record\""))
        return try await base.importFile(base.file("collection-source.txt", Data("original collection bytes".utf8)), name: "Collection resource")
    }
    func replaceResource(_ old: ResourceSnapshot, bytes: Data) throws -> ResourceSnapshot {
        let ref = CommitRequestRef(library: base.task.library, invocation: .fresh(), request: .fresh())
        let content = try base.task.store.stageResource(.init(request: ref, version: .init(object: old.metadata.reference.object, contentRevision: .fresh()),
            filename: old.content.filename, mediaType: old.content.mediaType, data: bytes))
        let metadata = try ResourceMetadata(reference: .init(object: old.metadata.reference.object, revision: .fresh()), name: old.metadata.name,
            createdAt: old.metadata.createdAt, modifiedAt: Instant(Date()))
        guard case .committed(let receipt) = try base.task.store.commitResource(.init(reference: ref,
            mutation: .edit(.init(metadata: metadata, expectedRevision: old.metadata.reference.revision, content: content)))) else {
            throw CoreCollectionFailure.invalidInput
        }
        return receipt.output
    }
}

final class CollectionAppFaultPort: CollectionPersistencePort, CollectionSearchPort, @unchecked Sendable {
    enum Mode: Sendable { case normal, lostReply, wrongReceiptRef, wrongReceiptOutput, wrongIndeterminate }
    enum ResultMode: Sendable { case normal, missing, unavailable, wrongRef, wrongLibrary }
    let base: TemporaryTaskStore
    private let lock = NSLock()
    private var storedMode: Mode = .normal
    private var storedResultMode: ResultMode = .normal
    private var storedRequests: [LocalCollectionRequest] = []
    private var storedRestorationChecks: [[CollectionRestorationCheck]] = []
    private var storedRestorationReply = RestorationReplyMode.normal
    private var targetBarrier: (barrier: CoreSearchBarrier, beforeLookup: Bool)?
    private var queryBarrier: CoreSearchBarrier?
    private var hitBarrier: CoreSearchBarrier?
    private var verificationBarrier: CoreSearchBarrier?
    var mode: Mode { get { lock.withLock { storedMode } } set { lock.withLock { storedMode = newValue } } }
    var resultMode: ResultMode { get { lock.withLock { storedResultMode } } set { lock.withLock { storedResultMode = newValue } } }
    var requests: [LocalCollectionRequest] { lock.withLock { storedRequests } }
    var restorationChecks: [[CollectionRestorationCheck]] { lock.withLock { storedRestorationChecks } }
    var restorationReply: RestorationReplyMode {
        get { lock.withLock { storedRestorationReply } }
        set { lock.withLock { storedRestorationReply = newValue } }
    }
    var page: CollectionPage?
    var readOverride: CollectionSnapshot?
    var resultOverride: CollectionStoredResult?
    init(_ base: TemporaryTaskStore) { self.base = base }
    func readCollection(_ ref: ObjectRef) throws -> CollectionSnapshot? { try readOverride ?? base.readCollection(ref) }
    func holdTargetRead(beforeLookup: Bool = false) -> CoreSearchBarrier {
        let barrier = CoreSearchBarrier()
        lock.withLock { targetBarrier = (barrier, beforeLookup) }
        return barrier
    }
    func readCollectionTarget(_ target: CollectionTargetLookup) throws -> CollectionSnapshot {
        let barrier = lock.withLock { let value = targetBarrier; targetBarrier = nil; return value }
        if barrier?.beforeLookup == true { barrier?.barrier.pause() }
        let result = try readOverride ?? base.readCollectionTarget(target)
        if barrier?.beforeLookup == false { barrier?.barrier.pause() }
        return result
    }
    func listCollections(limit: Int, after: ObjectID?) throws -> CollectionPage { try page ?? base.listCollections(limit: limit, after: after) }
    func listRecycledCollections(limit: Int, after: ObjectID?) throws -> CollectionPage {
        try base.listRecycledCollections(limit: limit, after: after)
    }
    func readCollectionRestoreTarget(_ target: CollectionTargetLookup) throws -> CollectionSnapshot {
        try readOverride ?? base.readCollectionRestoreTarget(target)
    }
    func verifyCollectionRestorations(_ checks: [CollectionRestorationCheck]) throws -> [CollectionRestorationVerification] {
        lock.withLock { storedRestorationChecks.append(checks) }
        return try restorationReply.transform(base.verifyCollectionRestorations(checks))
    }
    func commitCollection(_ request: LocalCollectionRequest) throws -> CommitOutcome<CollectionSnapshot> {
        lock.withLock { storedRequests.append(request) }
        if mode == .wrongIndeterminate {
            return .indeterminate(.init(library: request.reference.library, invocation: .fresh(), request: .fresh()))
        }
        let result = try base.commitCollection(request)
        if mode == .lostReply { throw CoreCollectionFailure.unresolved }
        if case .committed(let receipt) = result {
            if mode == .wrongReceiptRef {
                return .committed(.init(request: .init(library: request.reference.library, invocation: .fresh(), request: .fresh()),
                    commit: receipt.commit, output: receipt.output))
            }
            if mode == .wrongReceiptOutput {
                let old = receipt.output, wrong = try CollectionSnapshot(reference: old.reference, title: "wrong payload",
                    createdAt: old.createdAt, modifiedAt: old.modifiedAt, members: old.members)
                return .committed(.init(request: receipt.request, commit: receipt.commit, output: wrong))
            }
        }
        return result
    }
    func readCollectionResult(_ ref: CommitRequestRef) throws -> CollectionStoredResult? {
        switch resultMode {
        case .missing: return nil
        case .unavailable: throw CoreCollectionFailure.unresolved
        default: break
        }
        if let resultOverride { return resultOverride }
        guard let result = try base.readCollectionResult(ref) else { return nil }
        if resultMode == .wrongRef {
            return try .init(request: .init(reference: .init(library: ref.library, invocation: .fresh(), request: .fresh()),
                mutation: result.request.mutation), baseline: result.baseline, output: result.output, commitID: result.commitID)
        }
        if resultMode == .wrongLibrary {
            let library = LibraryID.fresh(), old = result.output
            let value = try CollectionSnapshot(reference: .init(object: .init(library: library, object: old.reference.object.object),
                revision: old.reference.revision), title: old.title, createdAt: old.createdAt, modifiedAt: old.modifiedAt, members: [])
            return try .init(request: .init(reference: .init(library: library, invocation: ref.invocation, request: ref.request),
                mutation: .create(value)), baseline: nil, output: value, commitID: result.commitID)
        }
        return result
    }
    func resolveCollection(_ ref: CommitRequestRef) throws -> CommitOutcome<CollectionSnapshot>? { try base.resolveCollection(ref) }
    func searchCollection(_ collection: ObjectRevisionRef, budget: ContentSearchBudget,
                          cancellation: ContentSearchCancellation) throws -> CollectionSearchSnapshot {
        let barrier = takeBarrier(\.queryBarrier)
        let value = try base.searchCollection(collection, budget: budget, cancellation: cancellation)
        barrier?.pause()
        return value
    }
    func collectionSearchPage(_ snapshot: CollectionSearchSnapshot, after cursor: ContentSearchCursor, limit: Int) throws -> ContentSearchPage {
        try base.collectionSearchPage(snapshot, after: cursor, limit: limit)
    }
    func openCollectionSearchHit(_ snapshot: CollectionSearchSnapshot, object: ObjectRef,
                                 location: ContentSearchLocation) throws -> ContentSearchOpened {
        let barrier = takeBarrier(\.hitBarrier)
        let value = try base.openCollectionSearchHit(snapshot, object: object, location: location)
        barrier?.pause()
        return value
    }
    func verifyCollectionSearchHit(_ snapshot: CollectionSearchSnapshot, object: ObjectRef, location: ContentSearchLocation) throws {
        let barrier = takeBarrier(\.verificationBarrier)
        try base.verifyCollectionSearchHit(snapshot, object: object, location: location)
        barrier?.pause()
    }
    func holdQuery() -> CoreSearchBarrier { hold(\.queryBarrier) }
    func holdHit() -> CoreSearchBarrier { hold(\.hitBarrier) }
    func holdVerification() -> CoreSearchBarrier { hold(\.verificationBarrier) }
    private func hold(_ key: ReferenceWritableKeyPath<CollectionAppFaultPort, CoreSearchBarrier?>) -> CoreSearchBarrier {
        let barrier = CoreSearchBarrier()
        lock.withLock { self[keyPath: key] = barrier }
        return barrier
    }
    private func takeBarrier(_ key: ReferenceWritableKeyPath<CollectionAppFaultPort, CoreSearchBarrier?>) -> CoreSearchBarrier? {
        lock.withLock {
            let barrier = self[keyPath: key]
            self[keyPath: key] = nil
            return barrier
        }
    }
}

enum RestorationReplyMode: Sendable {
    case normal, reversed, missing, repeated, denied

    func transform(_ results: [CollectionRestorationVerification]) -> [CollectionRestorationVerification] {
        switch self {
        case .normal: results
        case .reversed: Array(results.reversed())
        case .missing: Array(results.dropLast())
        case .repeated: results.first.map { Array(repeating: $0, count: results.count) } ?? []
        case .denied: Array(results.dropLast()) + (results.last.map { [.init(check: $0.check, verified: false)] } ?? [])
        }
    }
}

extension CoreCollectionsSessionTests {
    @Test func openingACollectionBeyondTheCursorDoesNotBlockTheNextPage() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let library = f.base.task.library, instant = try Instant(Date(timeIntervalSince1970: 1))
        var seeded: [CollectionSnapshot] = []
        for index in 1...52 {
            let id = try #require(UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index)))
            let object = ObjectRef(library: library, object: .init(rawValue: id))
            let value = try CollectionSnapshot(reference: .init(object: object, revision: .fresh()),
                title: "Collection \(index)", createdAt: instant, modifiedAt: instant, members: [])
            let request = LocalCollectionRequest(reference: .init(library: library, invocation: .fresh(), request: .fresh()),
                mutation: .create(value))
            guard case .committed = try f.port.base.commitCollection(request) else { throw CoreCollectionFailure.invalidInput }
            seeded.append(value)
        }
        try await f.command("/collection list")
        #expect(f.collections.items == Array(seeded.prefix(50)))
        let cursor = try #require(f.collections.next)
        try await f.command("/collection open \"Collection 51\"")
        #expect(f.collections.items.count == 51 && f.collections.next == cursor)
        try await f.command("/collection rename \"Collection 51\" --title \"Current 51\"")
        let displayed = f.collections.items
        f.port.page = .init(items: Array(seeded.suffix(2)), next: nil)
        let more = "/collection more"; f.base.task.session.commandBuffer.text = more
        #expect(!f.workspace.submit(more)); await f.collections.work?.value
        #expect(f.collections.items == displayed && f.collections.next == cursor)
        #expect(f.base.task.session.commandBuffer.text == more)
        f.port.page = nil
        try await f.command(more)
        #expect(f.collections.items == displayed + [seeded[51]] && f.collections.next == nil)
    }
    @Test func beforeCursorAndCrossPageSameRevisionForgedRowsKeepTheWholePreviousPage() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }; _ = try await f.create("Known original")
        let original = try #require(f.collections.items.first)
        let forged = try CollectionSnapshot(reference: original.reference, title: "forged after leaving page",
            createdAt: original.createdAt, modifiedAt: original.modifiedAt, members: [])
        var page: [CollectionSnapshot] = []
        for _ in 0..<50 {
            page.append(try .init(reference: .init(object: .init(library: f.base.task.library, object: .fresh()), revision: .fresh()),
                title: "synthetic page", createdAt: original.createdAt, modifiedAt: original.modifiedAt, members: []))
        }
        page.sort { $0.reference.object.object.rawValue.uuidString < $1.reference.object.object.rawValue.uuidString }
        f.port.page = .init(items: page, next: page.last?.reference.object.object)
        try f.collections.reload(); await f.collections.work?.value
        #expect(f.collections.items == page)
        let cursor = f.collections.next
        let low = try CollectionSnapshot(reference: .init(object: .init(library: f.base.task.library,
            object: .init(rawValue: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!)), revision: .fresh()),
            title: "before cursor", createdAt: original.createdAt, modifiedAt: original.modifiedAt, members: [])
        f.port.page = .init(items: [low], next: nil)
        let more = "/collection more"; f.base.task.session.commandBuffer.text = more
        #expect(!f.workspace.submit(more)); await f.collections.work?.value
        #expect(f.collections.items == page && f.collections.next == cursor && f.base.task.session.commandBuffer.text == more)
        f.port.page = .init(items: [forged], next: nil)
        let refresh = "/collection list"; f.base.task.session.commandBuffer.text = refresh
        #expect(!f.workspace.submit(refresh)); await f.collections.work?.value
        #expect(f.collections.items == page && f.collections.next == cursor && f.base.task.session.commandBuffer.text == refresh)
    }
}

extension CoreCollectionsSessionTests {
    @Test func searchOpensTheCurrentCollectionPageAndDeletedCollectionsLeaveOrdinaryResults() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let object = try await f.create("Collection search needle")
        let search = try #require(f.workspace.search)
        #expect(f.workspace.invokeSearch(.query, input: .init(text: "Collection search needle", immediately: true)))
        await search.pendingOperation?.value
        #expect(search.items.count == 1 && search.items.first?.kind == .collection)
        #expect(f.workspace.invokeSearch(.open, input: .init(object: object, source: search.source)))
        await search.pendingOperation?.value; await f.collections.work?.value
        #expect(f.workspace.navigation.selectedTab == .collections && f.collections.editing == object && !search.isPresented)
        try await f.command("/collection delete \"Collection search needle\"")
        #expect(f.workspace.invokeSearch(.query, input: .init(text: "Collection search needle", immediately: true)))
        await search.pendingOperation?.value; #expect(search.items.isEmpty)
    }
    @Test(arguments: ["wrongObject", "wrongLibrary", "sameRevisionPayload", "deleted"])
    func fullReadBoundaryRejectsWrongValuesWithoutOpeningOrAcknowledging(mode: String) async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }; let object = try await f.create("Original read")
        let old = try #require(f.collections.items.first)
        let ref: ObjectRevisionRef
        if mode == "wrongObject" { ref = .init(object: .init(library: f.base.task.library, object: .fresh()), revision: .fresh()) }
        else if mode == "wrongLibrary" { ref = .init(object: .init(library: .fresh(), object: object.object), revision: old.reference.revision) }
        else { ref = old.reference }
        f.port.readOverride = try .init(reference: ref, title: mode == "sameRevisionPayload" ? "wrong payload" : old.title,
            createdAt: old.createdAt, modifiedAt: old.modifiedAt, isDeleted: mode == "deleted", members: [])
        let command = "/collection open id:\(object.object.rawValue.uuidString)"; f.base.task.session.commandBuffer.text = command
        #expect(!f.workspace.submit(command)); await f.collections.work?.value
        #expect(f.collections.items == [old] && f.collections.activeDraft?.baseline == old)
        #expect(f.base.task.session.commandBuffer.text == command)
    }
}

extension CoreCollectionsSessionTests {
    @Test func literalUnicodeNamesRemainIndependentForOpenSaveAndDiscardAndWrongEquivalentNameCannotAcknowledge() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let nfc = "Caf\u{e9}", nfd = "Cafe\u{301}"
        let first = try await f.create(nfc), second = try await f.create(nfd)
        #expect(first != second)
        try await f.command("/collection open \"\(nfc)\""); #expect(f.collections.editing == first)
        try await f.command("/collection open \"\(nfd)\""); #expect(f.collections.editing == second)
        try await f.command("/collection save --target \"\(nfc)\"")
        f.base.task.session.commandBuffer.text = "/collection discard --target \"\(nfc)\""
        #expect(f.workspace.submit(f.base.task.session.commandBuffer.text))
        #expect(f.collections.drafts[first] == nil && f.collections.drafts[second] != nil)
        f.port.readOverride = try f.base.task.store.readCollectionTarget(.name(nfd))
        let wrong = "/collection open \"\(nfc)\""; f.base.task.session.commandBuffer.text = wrong
        #expect(!f.workspace.submit(wrong)); await f.collections.work?.value
        #expect(f.collections.editing == second && f.collections.drafts[first] == nil)
        #expect(f.base.task.session.commandBuffer.text == wrong)
    }
    @Test func resourceOpenOnlyAcknowledgesAfterOriginalPreviewReadsBytesAndKeepsLaterInput() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }
        let resource = try await f.seedMixed(), object = try await f.create("Preview collection")
        #expect(!f.workspace.invokeCollection(.add, input: .init(target: .reference(object),
            memberTarget: .resource(.fixed(resource.content.reference)))))
        await f.collections.work?.value
        let member = try #require(f.collections.items.first?.members.first)
        let blob = f.base.task.root.appendingPathComponent("tasks.sqlite.resources/blob-" + resource.content.digest)
        let absent = f.base.task.root.appendingPathComponent("temporarily-unavailable-synthetic-bytes")
        try FileManager.default.moveItem(at: blob, to: absent)
        defer { if FileManager.default.fileExists(atPath: absent.path) { try? FileManager.default.moveItem(at: absent, to: blob) } }
        let command = "/collection open-member \"Preview collection\" --member \(member.id.rawValue.uuidString)"
        f.base.task.session.commandBuffer.text = command
        #expect(!f.workspace.submit(command)); await f.collections.work?.value; await f.workspace.resourcePreviewWork?.value
        #expect(f.base.task.session.commandBuffer.text == command && f.workspace.resourcePreview?.read == nil)
        try FileManager.default.moveItem(at: absent, to: blob)
        #expect(!f.workspace.submit(command)); f.base.task.session.commandBuffer.text = "later input"
        await f.collections.work?.value; await f.workspace.resourcePreviewWork?.value
        #expect(f.workspace.resourcePreview?.read?.content.reference == resource.content.reference)
        #expect(f.base.task.session.commandBuffer.text == "later input")
        f.base.task.session.commandBuffer.text = command
        #expect(!f.workspace.submit(command)); await f.collections.work?.value; await f.workspace.resourcePreviewWork?.value
        #expect(f.base.task.session.commandBuffer.text.isEmpty)
    }
}
