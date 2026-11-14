import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreSearchSessionTests {
    @Test func lateQueryNeverReplacesTheNewerQueryAndReadsAreOffMainActor() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        _ = try f.seedTask("first"); let second = try f.seedTask("second")
        let gate = f.port.holdSearch("first")
        let old = f.search.search("first", localeIdentifier: "en_US_POSIX", immediately: true)
        try await gate.wait()
        await f.search.search("second", localeIdentifier: "en_US_POSIX", immediately: true)?.value
        gate.release(); await old?.value
        #expect(f.search.query?.text == "second")
        #expect(f.search.items.map { $0.object.object } == [second.definition.reference.object])
        #expect(f.port.mainThreadReads == 0)
    }

    @Test(arguments: ["clear", "command", "cancel"])
    func inputModesInvalidateAQueryEvenWhenItsCancelledReadReturnsAValue(mode: String) async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        _ = try f.seedTask("needle")
        let gate = f.port.holdSearch("needle")
        let old = f.search.search("needle", localeIdentifier: "en_US_POSIX", immediately: true)
        try await gate.wait()
        switch mode {
        case "clear": f.search.clear()
        case "command": f.search.enterCommand()
        default: f.search.cancel()
        }
        gate.release(); await old?.value
        #expect(f.search.items.isEmpty && f.search.snapshot == nil)
        #expect(mode == "cancel" ? f.search.phase == .cancelled : !f.search.isPresented)
    }

    @Test func invalidOpenInTheCurrentSnapshotCancelsTheOlderOpenWithoutPublishingIt() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let a = try f.seedTask("open A")
        await f.search.search("open A", localeIdentifier: "en_US_POSIX", immediately: true)?.value
        var opened: [ObjectRef] = []
        f.search.onOpen = { value, _ in opened.append(value.hit.object.object) }
        let gate = f.port.holdOpen(a.definition.reference.object)
        let old = f.search.open(a.definition.reference.object, from: f.search.source)
        try await gate.wait()
        let source = f.search.source
        #expect(f.search.open(.init(library: .fresh(), object: .fresh()), from: source) == nil)
        #expect(!f.search.isOpening && f.search.phase == .failed)
        gate.release(); await old?.value
        #expect(opened.isEmpty && f.search.completedOperation == nil)
    }

    @Test func oldResultCallbacksDoNotCancelANewerQueryOrRebindItsLocation() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let object = try f.seedTask("foo", body: "bar").definition.reference.object
        await f.search.search("foo", localeIdentifier: "en_US_POSIX", immediately: true)?.value
        let oldSource = f.search.source, oldLocation = try #require(f.search.items.first?.locations.first)
        var opened = 0; f.search.onOpen = { _, _ in opened += 1 }
        let gate = f.port.holdSearch("bar")
        let current = f.search.search("bar", localeIdentifier: "en_US_POSIX", immediately: true)
        try await gate.wait()
        #expect(f.search.open(object, location: oldLocation, from: oldSource) == nil)
        #expect(f.search.loadMore(from: oldSource) == nil)
        #expect(f.search.phase == .searching)
        gate.release(); await current?.value
        let completed = f.search.completedOperation
        #expect(f.search.open(object, location: oldLocation, from: oldSource) == nil)
        #expect(f.search.query?.text == "bar" && f.search.phase == .results)
        #expect(f.search.completedOperation == completed && opened == 0)
        #expect(f.search.items.first?.locations.first != oldLocation)
    }

    @Test func replacingScopeDiscardsOldWorkAndItsFrozenCursorCannotCrossQueryOrScope() async throws {
        let f = try CoreSearchFixture(), other = try CoreSearchFixture()
        defer { f.close(); other.close() }
        _ = try f.seedTask("needle old")
        _ = try f.seedTask("needle more")
        let oldSnapshot = try f.task.store.search(.init(query: .init(library: f.task.library, text: "needle", localeIdentifier: "en")),
            cancellation: .init())
        let cursor = try #require(try oldSnapshot.page(query: oldSnapshot.query, limit: 1).next)
        let gate = f.port.holdSearch("needle")
        let old = f.search.search("needle", localeIdentifier: "en", immediately: true)
        try await gate.wait()
        let target = try other.seedTask("needle new")
        f.search.replace(port: other.port, objects: other.task.store, library: other.task.library)
        await f.search.search("needle", localeIdentifier: "en", immediately: true)?.value
        gate.release(); await old?.value
        #expect(f.search.items.map { $0.object.object } == [target.definition.reference.object])
        #expect(throws: ContentSearchError.queryMismatch) {
            try oldSnapshot.page(query: .init(library: other.task.library, text: "needle", localeIdentifier: "en"), after: cursor, limit: 1)
        }
        #expect(throws: ContentSearchError.queryMismatch) {
            try oldSnapshot.page(query: .init(library: f.task.library, text: "changed", localeIdentifier: "en"), after: cursor, limit: 1)
        }
    }

    @Test func changedResultIsRejectedBeforeNavigationAndPartialEmptyCancellationRemainDistinct() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let a = try f.seedTask("needle")
        _ = try f.seedTask("another")
        await f.search.search("needle", localeIdentifier: "en", immediately: true)?.value
        let mutation = try CoreTaskRequests.mutation(.edit, fields: ["title": "changed", "body": "new"], item: a, library: f.task.library)
        _ = try f.task.store.commit(.init(reference: f.task.request(), mutation: mutation))
        var opened = 0; f.search.onOpen = { _, _ in opened += 1 }
        await f.search.open(a.definition.reference.object)?.value
        #expect(f.search.phase == .stale && opened == 0)
        let limited = CoreSearchSession(port: f.port, objects: f.task.store, library: f.task.library,
            settle: .zero, budget: .init(maxObjects: 1, maxMatches: 2000))
        await limited.search("unmatched", localeIdentifier: "en", immediately: true)?.value
        #expect(limited.phase == .partial && limited.items.isEmpty)
        await f.search.search("unmatched", localeIdentifier: "en", immediately: true)?.value
        #expect(f.search.phase == .empty)
        let zero = CoreSearchSession(port: f.port, objects: f.task.store, library: f.task.library,
            settle: .zero, budget: .init(maxObjects: 0, maxMatches: 0))
        await zero.search("needle", localeIdentifier: "en", immediately: true)?.value
        #expect(zero.phase == .partial && zero.items.isEmpty)
        let invalid = CoreSearchSession(port: f.port, objects: f.task.store, library: f.task.library,
            settle: .zero, budget: .init(maxObjects: -1, maxMatches: -1))
        await invalid.search("needle", localeIdentifier: "en", immediately: true)?.value
        #expect(invalid.phase == .failed)
    }
    @Test func newerValidOpenWinsEvenWhenTheOlderOpenArrivesAfterIt() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let a = try f.seedTask("open A"), b = try f.seedTask("open B")
        await f.search.search("open", localeIdentifier: "en", immediately: true)?.value
        let source = f.search.source
        var opened: [ObjectRef] = []
        f.search.onOpen = { value, _ in opened.append(value.hit.object.object) }
        let gate = f.port.holdOpen(a.definition.reference.object)
        let old = f.search.open(a.definition.reference.object, from: source)
        try await gate.wait()
        await f.search.open(b.definition.reference.object, from: source)?.value
        let completed = f.search.completedOperation
        #expect(opened == [b.definition.reference.object])
        gate.release(); await old?.value
        #expect(opened == [b.definition.reference.object])
        #expect(f.search.completedOperation == completed && !f.search.isOpening)
    }

}
