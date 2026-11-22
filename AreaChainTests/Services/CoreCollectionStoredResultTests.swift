import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import SQLite3
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCollectionStoredResultTests {
    @Test func freshCreateReplaceNoChangeAndDeleteOnlyReadCurrentAndNeverPopulateWritableIntents() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }; let object = try await f.create("Historical create")
        try await f.command("/collection rename \"Historical create\" --title \"Historical replace\"")
        try await f.command("/collection rename \"Historical replace\" --title \"Historical replace\"")
        let history = f.port.requests
        #expect(history.count == 3)
        try await f.command("/collection rename \"Historical replace\" --title \"Current authoritative title\"")
        let current = try #require(f.collections.items.first), commitCount = f.port.requests.count
        let buffer = CoreCommandBuffer(), fresh = CoreCollectionsSession(port: f.port, library: f.base.task.library, commandBuffer: buffer)
        let before = try counts(f)
        for request in history {
            try fresh.recover(request.reference, retry: true); await fresh.work?.value
            #expect(fresh.items == [current] && fresh.pendingReferences.isEmpty && fresh.canClose)
            #expect(f.port.requests.count == commitCount)
        }
        for mode in [CollectionAppFaultPort.ResultMode.missing, .unavailable] {
            f.port.resultMode = mode; buffer.text = "keep original query"
            try fresh.recover(history[0].reference, retry: true, command: buffer.capture(buffer.text)); await fresh.work?.value
            #expect(buffer.text == "keep original query" && f.port.requests.count == commitCount && fresh.items == [current])
        }
        f.port.resultMode = .normal
        let absent = CommitRequestRef(library: f.base.task.library, invocation: .fresh(), request: .fresh())
        try fresh.recover(absent, retry: true); await fresh.work?.value
        #expect(f.port.requests.count == commitCount && fresh.pendingReferences.isEmpty)
        #expect(try counts(f) == before)
        try await f.command("/collection delete \"Current authoritative title\"")
        let afterDelete = try counts(f), allHistory = history + [try #require(f.port.requests.last)], writes = f.port.requests.count
        let stored = try f.base.task.store.readCollection(object), tombstone = try #require(stored)
        for request in allHistory {
            try fresh.recover(request.reference, retry: true); await fresh.work?.value
            #expect(fresh.items.isEmpty && fresh.editing == nil && fresh.pendingReferences.isEmpty)
            #expect(fresh.messageKey == "collections.verifiedDeleted" && f.port.requests.count == writes)
            #expect(try f.base.task.store.readCollection(object) == tombstone)
            #expect(try counts(f) == afterDelete)
        }
    }
    @Test(arguments: [CollectionAppFaultPort.ResultMode.missing, .unavailable, .wrongRef, .wrongLibrary])
    func freshBadStoredResultsPreserveCommandAndDoNotCommitOrChangeRows(mode: CollectionAppFaultPort.ResultMode) async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }; _ = try await f.create("Read-only fact")
        let request = try #require(f.port.requests.first), before = try counts(f), writes = f.port.requests.count
        let buffer = CoreCommandBuffer(), fresh = CoreCollectionsSession(port: f.port, library: f.base.task.library, commandBuffer: buffer)
        f.port.resultMode = mode; buffer.text = "preserved verification"
        try fresh.recover(request.reference, retry: true, command: buffer.capture(buffer.text)); await fresh.work?.value
        #expect(fresh.items.isEmpty && fresh.editing == nil && fresh.pendingReferences.isEmpty && fresh.canClose)
        #expect(buffer.text == "preserved verification" && f.port.requests.count == writes)
        #expect(try counts(f) == before)
    }
    @Test func validStoredResultWithWrongCurrentObjectOrLibraryCannotOpenOrAcknowledge() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }; _ = try await f.create("Current check")
        let request = try #require(f.port.requests.first), original = try #require(f.collections.items.first)
        let writes = f.port.requests.count, before = try counts(f)
        for foreign in [false, true] {
            let object = ObjectRef(library: foreign ? .fresh() : f.base.task.library, object: .fresh())
            f.port.readOverride = try .init(reference: .init(object: object, revision: .fresh()), title: original.title,
                createdAt: original.createdAt, modifiedAt: original.modifiedAt, members: [])
            let buffer = CoreCommandBuffer(), fresh = CoreCollectionsSession(port: f.port, library: f.base.task.library, commandBuffer: buffer)
            buffer.text = "do not acknowledge bad current"
            try fresh.recover(request.reference, retry: true, command: buffer.capture(buffer.text)); await fresh.work?.value
            #expect(fresh.items.isEmpty && fresh.editing == nil && buffer.text == "do not acknowledge bad current")
            #expect(f.port.requests.count == writes && fresh.pendingReferences.isEmpty)
        }
        f.port.readOverride = nil; #expect(try counts(f) == before)
    }
    @Test func freshHistoricalVerificationDoesNotAcknowledgeLaterInputOrBecomeWritableAfterSuccess() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }; _ = try await f.create("Late readonly query")
        let request = try #require(f.port.requests.first), before = try counts(f), writes = f.port.requests.count
        let buffer = CoreCommandBuffer(), fresh = CoreCollectionsSession(port: f.port, library: f.base.task.library, commandBuffer: buffer)
        buffer.text = "original query"; let submission = buffer.capture(buffer.text)
        try fresh.recover(request.reference, retry: true, command: submission); buffer.text = "later user text"
        await fresh.work?.value
        #expect(fresh.items.count == 1 && buffer.text == "later user text" && fresh.pendingReferences.isEmpty)
        f.port.resultMode = .missing; buffer.text = "retry still readonly"
        try fresh.recover(request.reference, retry: true, command: buffer.capture(buffer.text)); await fresh.work?.value
        #expect(buffer.text == "retry still readonly" && f.port.requests.count == writes)
        #expect(try counts(f) == before)
    }
    private func counts(_ fixture: CollectionsAppFixture) throws -> [String: Int64] {
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(fixture.base.task.root.appendingPathComponent("tasks.sqlite").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var result: [String: Int64] = [:]
        for table in ["objects", "collections", "collection_members", "requests", "tasks", "records", "resources", "resource_versions"] {
            var statement: OpaquePointer?
            try #require(sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM \(table)", -1, &statement, nil) == SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            try #require(sqlite3_step(statement) == SQLITE_ROW); result[table] = sqlite3_column_int64(statement, 0)
        }
        return result
    }
}

extension CoreCollectionStoredResultTests {
    @Test func knownHistoricalAndCurrentFactsRejectOlderCurrentOrSameRevisionChangedResult() async throws {
        let f = try CollectionsAppFixture(); defer { f.close() }; _ = try await f.create("Original readonly version")
        let create = try #require(f.port.requests.first)
        let storedCreate = try f.base.task.store.readCollectionResult(create.reference), original = try #require(storedCreate)
        try await f.command("/collection rename \"Original readonly version\" --title \"Latest readonly version\"")
        let replace = try #require(f.port.requests.last), current = try #require(f.collections.items.first)
        let before = try counts(f), writes = f.port.requests.count, buffer = CoreCommandBuffer()
        let fresh = CoreCollectionsSession(port: f.port, library: f.base.task.library, commandBuffer: buffer)
        f.port.readOverride = original.output; buffer.text = "reject pre-commit baseline"
        try fresh.recover(replace.reference, retry: true, command: buffer.capture(buffer.text)); await fresh.work?.value
        #expect(fresh.items.isEmpty && buffer.text == "reject pre-commit baseline")
        f.port.readOverride = nil
        try fresh.recover(create.reference, retry: true); await fresh.work?.value; #expect(fresh.items == [current])
        f.port.readOverride = original.output; buffer.text = "do not lower known current"
        try fresh.recover(create.reference, retry: true, command: buffer.capture(buffer.text)); await fresh.work?.value
        #expect(fresh.items == [current] && buffer.text == "do not lower known current")
        f.port.readOverride = nil
        let changed = try ManualCollectionSnapshot(reference: original.output.reference, title: "same revision forged",
            createdAt: original.output.createdAt, modifiedAt: original.output.modifiedAt, members: [])
        f.port.resultOverride = try .init(request: .init(reference: create.reference, mutation: .create(changed)),
            baseline: nil, output: changed, commitID: original.commitID)
        buffer.text = "do not replace verified full result"
        try fresh.recover(create.reference, retry: true, command: buffer.capture(buffer.text)); await fresh.work?.value
        #expect(fresh.items == [current] && buffer.text == "do not replace verified full result")
        #expect(f.port.requests.count == writes && fresh.pendingReferences.isEmpty)
        #expect(try counts(f) == before)
    }
}
