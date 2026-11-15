import AppKit
import ApplicationCore
import CryptoKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreResourceDeliveryAdapterTests {
    @Test func originalBytesStreamWithoutOverwriteAndOriginalIdentityResolvesWithoutRereadingTheSource() throws {
        let fixture = try DeliveryAdapterFixture(); defer { fixture.close() }
        let files = try CoreResourceDeliveryFiles.testing(session: fixture.session)
        let bytes = Data(repeating: 23, count: 1024 * 1024 + 17)
        let source = DeliveryAdapterBytes(bytes)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let payload = CoreResourceDeliveryPayload(source: source, byteCount: bytes.count, digest: digest, mediaType: "application/octet-stream")
        let id = UUID(), receipt = try files.write(id, name: "original.bin", payload: payload)
        #expect(receipt.byteCount == bytes.count && source.maximumRequested == 1024 * 1024)
        let exported = try Data(contentsOf: files.root.appendingPathComponent("original.bin"))
        #expect(exported == bytes)
        let readCount = source.readCount, confirmed = try files.resolve(id, name: "original.bin", payload: payload)
        #expect(confirmed == receipt && source.readCount == readCount)
        #expect(throws: CoreResourceDeliveryFailure.existingFile) {
            try files.write(UUID(), name: "original.bin", payload: payload)
        }
        #expect(throws: CoreResourceDeliveryFailure.invalidInput) {
            try files.write(UUID(), name: "../escape.bin", payload: payload)
        }
        let stillSame = try Data(contentsOf: files.root.appendingPathComponent("original.bin"))
        #expect(stillSame == bytes)
    }

    @Test func namedPasteboardFactoryRejectsMissingOrSystemNamesBeforeOpeningAndOnlyOwnBoardGetsTypedBytes() async throws {
        #expect(throws: CoreResourceDeliveryFailure.unavailable) { try CoreResourceDeliveryPasteboard(name: nil) }
        #expect(throws: CoreResourceDeliveryFailure.unavailable) { try CoreResourceDeliveryPasteboard(name: "NSGeneralPboard") }
        let name = "com.areachain.privacy-qa.delivery." + UUID().uuidString
        let sink = try CoreResourceDeliveryPasteboard(name: name)
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let bytes = try fixture.image(), digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let payload = CoreResourceDeliveryPayload(source: CoreResourceDeliveryData(data: bytes), byteCount: bytes.count,
            digest: digest, mediaType: "image/png")
        let id = UUID(), before = sink.changeCount
        let receipt = try await sink.write(id, payload: payload, expectedChange: before)
        let board = NSPasteboard(name: .init(name))
        #expect(board.data(forType: .png) == bytes && board.pasteboardItems?.count == 1)
        #expect(board.pasteboardItems?.first?.types == [.png])
        let delivered = sink.changeCount
        let replay = try await sink.write(id, payload: payload, expectedChange: before)
        #expect(replay == receipt && sink.changeCount == delivered)
    }

    @Test func invalidDigestAndOverBudgetNeverClearAnExistingNamedBoardAndExternalChangesRejectReplay() async throws {
        let name = "com.areachain.privacy-qa.delivery." + UUID().uuidString
        let sink = try CoreResourceDeliveryPasteboard(name: name), board = NSPasteboard(name: .init(name))
        defer { board.releaseGlobally() }
        let bytes = Data("owned baseline".utf8), payload = deliveryPayload(bytes)
        let id = UUID(), before = sink.changeCount
        _ = try await sink.write(id, payload: payload, expectedChange: before, text: true)
        let delivered = sink.changeCount
        let bad = CoreResourceDeliveryPayload(source: payload.source, byteCount: bytes.count, digest: "bad", mediaType: "text/plain")
        await #expect(throws: CoreResourceDeliveryFailure.integrity) { try await sink.write(UUID(), payload: bad, expectedChange: delivered) }
        let huge = CoreResourceDeliveryPayload(source: DeliveryOversizedSource(), byteCount: CoreResourceDeliveryPasteboard.maximumBytes + 1,
            digest: "none", mediaType: "image/png")
        await #expect(throws: CoreResourceDeliveryFailure.byteBudget) { try await sink.write(UUID(), payload: huge, expectedChange: delivered) }
        #expect(sink.changeCount == delivered && board.string(forType: .string) == "owned baseline")
        board.clearContents(); board.setString("external synthetic change", forType: .string)
        let changed = sink.changeCount
        await #expect(throws: CoreResourceDeliveryFailure.changed) { try await sink.write(id, payload: payload, expectedChange: before, text: true) }
        #expect(sink.changeCount == changed && board.string(forType: .string) == "external synthetic change")
        for multipleItems in [false, true] {
            let first = NSPasteboardItem(); first.setString("same explicit text", forType: .string)
            let second = NSPasteboardItem(); second.setString("second item", forType: .string)
            if !multipleItems { first.setData(Data([1, 2]), forType: .png) }
            board.clearContents(); board.writeObjects(multipleItems ? [first, second] : [first])
            let change = sink.changeCount
            #expect(throws: CoreResourceDeliveryFailure.changed) { try sink.resolve(id) }
            await #expect(throws: CoreResourceDeliveryFailure.changed) { try await sink.write(id, payload: payload, expectedChange: before, text: true) }
            #expect(sink.changeCount == change && board.pasteboardItems?.count == (multipleItems ? 2 : 1))
        }
    }

    @Test func cancellationWhileReadingDoesNotClearTheNamedBoard() async throws {
        let name = "com.areachain.privacy-qa.delivery." + UUID().uuidString
        let sink = try CoreResourceDeliveryPasteboard(name: name), board = NSPasteboard(name: .init(name))
        defer { board.releaseGlobally() }
        let initial = deliveryPayload(Data("keep".utf8))
        _ = try await sink.write(UUID(), payload: initial, expectedChange: sink.changeCount, text: true)
        let before = sink.changeCount, source = DeliveryHeldSource(Data("cancelled".utf8))
        defer { source.barrier.release() }
        let payload = CoreResourceDeliveryPayload(source: source, byteCount: source.byteCount,
            digest: deliveryPayload(source.data).digest, mediaType: "text/plain")
        let write = Task { try await sink.write(UUID(), payload: payload, expectedChange: before, text: true) }
        try await source.barrier.wait(); write.cancel(); source.barrier.release()
        await #expect(throws: CancellationError.self) { try await write.value }
        #expect(sink.changeCount == before && board.string(forType: .string) == "keep")
    }

    @Test func cancellationAfterTheFinalSourceReadCannotPublishAFile() async throws {
        let fixture = try DeliveryAdapterFixture(); defer { fixture.close() }
        let files = try CoreResourceDeliveryFiles.testing(session: fixture.session), source = DeliveryHeldSource(Data("cancelled file".utf8))
        defer { source.barrier.release() }
        let payload = CoreResourceDeliveryPayload(source: source, byteCount: source.byteCount,
            digest: deliveryPayload(source.data).digest, mediaType: "application/octet-stream")
        let write = Task.detached { try files.write(UUID(), name: "cancelled.bin", payload: payload) }
        try await source.barrier.wait(); write.cancel(); source.barrier.release()
        await #expect(throws: CancellationError.self) { try await write.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.root.path).isEmpty)
    }

    @Test func aSourceChangedErrorDoesNotMasqueradeAsAConfirmedDestinationConflict() async throws {
        let fixture = try DeliveryAdapterFixture(); defer { fixture.close() }
        let files = try CoreResourceDeliveryFiles.testing(session: fixture.session)
        let payload = CoreResourceDeliveryPayload(source: DeliveryChangedSource(), byteCount: 1, digest: "none", mediaType: "image/png")
        #expect(throws: CoreResourceDeliveryFailure.integrity) { try files.write(UUID(), name: "source.bin", payload: payload) }
        let sink = try CoreResourceDeliveryPasteboard(name: "com.areachain.privacy-qa.delivery." + UUID().uuidString)
        let before = sink.changeCount
        await #expect(throws: CoreResourceDeliveryFailure.integrity) { try await sink.write(UUID(), payload: payload, expectedChange: before) }
        #expect(sink.changeCount == before)
    }

    @Test func replacedDestinationAndReplacedExportsRootCannotConfirmOriginalDelivery() throws {
        let fixture = try DeliveryAdapterFixture(); defer { fixture.close() }
        let files = try CoreResourceDeliveryFiles.testing(session: fixture.session), payload = deliveryPayload(Data("original".utf8)), id = UUID()
        _ = try files.write(id, name: "owned.bin", payload: payload)
        let destination = files.root.appendingPathComponent("owned.bin")
        try FileManager.default.removeItem(at: destination)
        try Data("replacement".utf8).write(to: destination)
        #expect(throws: CoreResourceDeliveryFailure.changed) { try files.resolve(id, name: "owned.bin", payload: payload) }
        try FileManager.default.removeItem(at: destination)
        #expect(throws: CoreResourceDeliveryFailure.changed) { try files.write(id, name: "owned.bin", payload: payload) }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        let moved = fixture.session.root.appendingPathComponent("OwnedExports")
        try FileManager.default.moveItem(at: files.root, to: moved)
        try FileManager.default.createSymbolicLink(at: files.root, withDestinationURL: moved)
        #expect(throws: CoreResourceDeliveryFailure.changed) { try files.write(UUID(), name: "new.bin", payload: payload) }
        #expect(!FileManager.default.fileExists(atPath: moved.appendingPathComponent("new.bin").path))
    }
}

private func deliveryPayload(_ bytes: Data) -> CoreResourceDeliveryPayload {
    .init(source: CoreResourceDeliveryData(data: bytes), byteCount: bytes.count,
        digest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), mediaType: "text/plain")
}
private struct DeliveryOversizedSource: ResourceByteSource {
    var byteCount: Int { CoreResourceDeliveryPasteboard.maximumBytes + 1 }
    func read(offset: Int, maximumByteCount: Int) throws -> Data { throw CoreResourceDeliveryFailure.failed }
}
private struct DeliveryChangedSource: ResourceByteSource {
    let byteCount = 1
    func read(offset: Int, maximumByteCount: Int) throws -> Data { throw CoreResourceDeliveryFailure.changed }
}
private final class DeliveryHeldSource: ResourceByteSource, @unchecked Sendable {
    let data: Data
    let barrier = CoreSearchBarrier()
    var byteCount: Int { data.count }
    init(_ data: Data) { self.data = data }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        if offset == 0 { barrier.pause() }
        return try CoreResourceDeliveryData(data: data).read(offset: offset, maximumByteCount: maximumByteCount)
    }
}

@MainActor private final class DeliveryAdapterFixture {
    let base: URL
    let session: InteractiveQASessionDescriptor
    init() throws {
        base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("delivery-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        let identifier = try #require(Bundle.main.bundleIdentifier)
        session = try .create(identifier: identifier, sessionID: UUID(), temporary: base)
    }
    func close() { try? FileManager.default.removeItem(at: base) }
}

private final class DeliveryAdapterBytes: ResourceByteSource, @unchecked Sendable {
    let data: Data
    private(set) var maximumRequested = 0
    private(set) var readCount = 0
    var byteCount: Int { data.count }
    init(_ data: Data) { self.data = data }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        maximumRequested = max(maximumRequested, maximumByteCount); readCount += 1
        return try CoreResourceDeliveryData(data: data).read(offset: offset, maximumByteCount: maximumByteCount)
    }
}
