import AppKit
import ApplicationCore
import CoreContracts
import CryptoKit
import Darwin
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreClipboardFilesReaderTests {
    @Test func retiredReaderRejectsSamplingObservationAndOriginalSourceOpen() async throws {
        let f = try ClipboardFilesFixture(); defer { f.close() }
        try f.put([try f.file("Before retirement.txt", Data([4]))])
        let reader = try f.reader(), original = try await reader.observe()
        let member = try #require(original.input.members.first), age = f.board.changeCount
        reader.retire()
        await #expect(throws: CoreClipboardFailure.unavailable) { _ = try await reader.sample() }
        await #expect(throws: CoreClipboardFailure.unavailable) { _ = try await reader.observe() }
        #expect(throws: CoreClipboardFailure.unavailable) { _ = try reader.source(for: member) }
        #expect(f.board.changeCount == age)
    }

    @Test func ownBoardFreezesOrderDuplicateFilesIndependentTargetsAndZeroBytes() async throws {
        let f = try ClipboardFilesFixture(); defer { f.close() }
        let file = try f.file("B 中文.txt", Data("literal /task create\n中文".utf8)), empty = try f.file("A empty.bin", Data())
        try f.put([file, empty, file])
        let reader = try f.reader(), observed = try await reader.observe(), members = observed.input.members
        #expect(members.map(\.resource.content.filename) == ["B 中文.txt", "A empty.bin", "B 中文.txt"])
        #expect(members[0].source == members[2].source)
        #expect(Set(members.map(\.id)).count == 3 && Set(members.map(\.request.reference)).count == 3)
        #expect(Set(members.map(\.resource.metadata.reference.object)).count == 3)
        #expect(members[0].resource.content.digest == members[2].resource.content.digest)
        #expect(members[1].resource.content.byteCount == 0)
        #expect(members[1].resource.content.digest == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        for member in members {
            let source = try reader.source(for: member); defer { source.close() }
            #expect(source.frozenIdentity == member.source.identity)
            #expect(source.frozenIdentity.split(separator: ":").count == 7)
            #expect(source.byteCount == member.resource.content.byteCount)
            #expect(member.resource.metadata.createdAt == observed.input.capturedAt)
            let data = try source.read(offset: 0, maximumByteCount: 1024)
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == member.resource.content.digest)
        }
    }
    @Test func batchesDoNotKeepOneFileDescriptorPerMemberOrCapTheObservedListAtTwoHundred() async throws {
        let f = try ClipboardFilesFixture(); defer { f.close() }
        let file = try f.file("repeat.txt", Data([7]))
        try f.put(Array(repeating: file, count: 257))
        let observed = try await f.reader().observe()
        #expect(observed.input.members.count == 257)
        #expect(Set(observed.input.members.map(\.request.reference)).count == 257)
    }
    @Test func eachExplicitExecutionHasNewTargetsButKeepsTheSameFrozenObservationAndSourceFacts() async throws {
        let f = try ClipboardFilesFixture(); defer { f.close() }
        let file = try f.file("literal.txt", Data("file bytes".utf8))
        try f.put([file, file]); let observed = try await f.reader().observe(), at = Date()
        let first = try observed.executionInput(at: at), second = try observed.executionInput(at: at)
        #expect(first.reference != second.reference && first.reference != observed.input.reference)
        #expect(first.observation == observed.input.observation && second.observation == first.observation)
        #expect(first.capturedAt == observed.input.capturedAt && second.capturedAt == first.capturedAt)
        for (left, right) in zip(first.members, second.members) {
            #expect(left.id != right.id && left.request.reference != right.request.reference)
            #expect(left.resource.metadata.reference.object != right.resource.metadata.reference.object)
            #expect(left.resource.content.reference != right.resource.content.reference)
            #expect(left.source == right.source && left.source == observed.input.members[0].source)
            #expect(left.resource.content.digest == right.resource.content.digest)
            #expect(left.resource.metadata.createdAt.value == at && left.resource.metadata.modifiedAt.value == at)
        }
    }
    @Test func factoryRejectsSystemNamesAndOnlyTypedFileURLsInsideTheRootCanBeRead() async throws {
        let f = try ClipboardFilesFixture(); defer { f.close() }
        for name in ["NSGeneralPboard", "general", "", "com.areachain.privacy-qa.no-files"] {
            #expect(throws: CoreClipboardFailure.unavailable) {
                _ = try CoreClipboardFilesReader(name: name, sourceReader: .init(root: f.sources), library: f.library)
            }
        }
        let file = try f.file("inside.txt", Data([1])), reader = try f.reader()
        let plain = NSPasteboardItem(); plain.setString(file.path, forType: .string)
        f.board.clearContents(); try #require(f.board.writeObjects([plain]))
        await #expect(throws: CoreClipboardFailure.unsupported) { try await reader.observe() }
        for value in [file.path, "https://synthetic.invalid/file", "file://remote.invalid" + file.path] {
            let item = NSPasteboardItem(); item.setData(Data(value.utf8), forType: .fileURL)
            f.board.clearContents(); try #require(f.board.writeObjects([item]))
            await #expect(throws: (any Error).self) { try await reader.observe() }
        }
        let outside = f.base.appendingPathComponent("outside.txt"); try Data([3]).write(to: outside)
        let directory = f.sources.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let linked = f.sources.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: file)
        let linkedDirectory = f.sources.appendingPathComponent("linked-folder")
        try FileManager.default.createSymbolicLink(at: linkedDirectory, withDestinationURL: directory)
        try Data([4]).write(to: directory.appendingPathComponent("file.txt"))
        for url in [outside, directory, linked, linkedDirectory.appendingPathComponent("file.txt")] {
            try f.put([url]); await #expect(throws: (any Error).self) { try await reader.observe() }
        }
    }
    @Test func changedOriginalIdentityCannotBeReopenedAsTheFrozenSource() async throws {
        let f = try ClipboardFilesFixture(); defer { f.close() }
        let file = try f.file("original.txt", Data([1]))
        try f.put([file]); let reader = try f.reader(), observation = try await reader.observe()
        let member = try #require(observation.input.members.first)
        try Data([1, 2, 3]).write(to: file)
        #expect { _ = try reader.source(for: member) } throws: { error in
            if case CoreResourceSourceError.changed = error { true } else { false }
        }
    }
    @Test func escapedSeparatorsNULAndDotSegmentsAreRejectedBeforeAnyHashing() async throws {
        let f = try ClipboardFilesFixture(); defer { f.close() }
        let ordinary = try f.file("literal% 中文.txt", Data([9]))
        try f.put([ordinary]); let safeReader = try f.reader(), observation = try await safeReader.observe()
        let member = try #require(observation.input.members.first), reopened = try safeReader.source(for: member)
        defer { reopened.close() }
        #expect(member.source.relativePath == "literal% 中文.txt")
        let originalByte = try reopened.read(offset: 0, maximumByteCount: 1)
        #expect(originalByte == Data([9]))
        let reader = try f.reader(checkpoint: { _ in throw ClipboardFilesProbeError.unexpectedHash })
        for suffix in ["/nested%2F..%2F..%2Foutside.txt", "/inside.txt%00ignored", "/%2e%2e/outside.txt"] {
            let url = try #require(URL(string: f.sources.absoluteString + suffix))
            #expect(throws: CoreResourceSourceError.self, "Reject raw decoded URL before IO: \(url.absoluteString)") {
                _ = try CoreClipboardFileInput.relativePath(url, reader: .init(root: f.sources))
            }
            try f.put([url])
            await #expect(throws: CoreResourceSourceError.self, "Reject raw decoded URL before hashing: \(url.absoluteString)") {
                try await reader.observe()
            }
        }
    }
    @Test func sourceMutationDuringHashingRejectsTheWholeObservation() async throws {
        let f = try ClipboardFilesFixture(); defer { f.close() }
        let file = try f.file("changing.txt", Data([1]))
        try f.put([file])
        let reader = try f.reader(checkpoint: { _ in try Data([1, 2, 3]).write(to: file) })
        await #expect { try await reader.observe() } throws: { error in
            if case CoreResourceSourceError.changed = error { true } else { false }
        }
    }
    @Test(arguments: [false, true]) func boardChangesAndCancellationAreCheckedAfterBackgroundHashing(cancel: Bool) async throws {
        let f = try ClipboardFilesFixture(); defer { f.close() }
        let file = try f.file("barrier.txt", Data([1]))
        try f.put([file]); let barrier = ClipboardFilesHashBarrier(), reader = try f.reader(checkpoint: barrier.checkpoint)
        let work = Task { try await reader.observe() }
        try await barrier.waitUntilEntered()
        if cancel { work.cancel() } else { try f.put([file]) }
        barrier.release()
        if cancel { await #expect(throws: CancellationError.self) { try await work.value } }
        else { await #expect(throws: CoreClipboardFailure.changed) { try await work.value } }
    }
    @Test func sampleOnlyCreatesOrdinaryFilesInTheApprovedRootAndUsesTheSameObservationPath() async throws {
        let f = try ClipboardFilesFixture(); defer { f.close() }
        let observed = try await f.reader().sample()
        #expect(observed.input.members.count == 3)
        #expect(observed.input.members[1].resource.content.byteCount == 0)
        #expect(observed.input.members[0].resource.content.digest == observed.input.members[2].resource.content.digest)
        #expect(observed.input.members.allSatisfy { $0.source.relativePath.hasPrefix("clipboard-files-") })
    }
}
private enum ClipboardFilesProbeError: Error { case unexpectedHash }

@MainActor private final class ClipboardFilesFixture {
    let base: URL
    let sources: URL
    let library = LibraryID.fresh()
    let name = "com.areachain.privacy-qa.files-tests.clipboard." + UUID().uuidString
    let board: NSPasteboard
    init() throws {
        base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("areachain-files-" + UUID().uuidString)
        sources = base.appendingPathComponent("ResourceSources")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        board = NSPasteboard(name: .init(name))
    }
    func close() { board.releaseGlobally(); try? FileManager.default.removeItem(at: base) }
    func file(_ name: String, _ data: Data) throws -> URL {
        let url = sources.appendingPathComponent(name); try data.write(to: url); return url
    }
    func put(_ urls: [URL]) throws {
        let items = urls.map { url in
            let item = NSPasteboardItem(); item.setData(Data(url.absoluteString.utf8), forType: .fileURL); return item
        }
        board.clearContents(); try #require(board.writeObjects(items))
    }
    func reader(checkpoint: @escaping @Sendable (Int) throws -> Void = { _ in }) throws -> CoreClipboardFilesReader {
        try .init(name: name, sourceReader: .init(root: sources), library: library, hashCheckpoint: checkpoint)
    }
}
private final class ClipboardFilesHashBarrier: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var entered = false
    func checkpoint(_ index: Int) throws {
        let first = lock.withLock { if entered { return false }; entered = true; return true }
        if first { _ = semaphore.wait(timeout: .now() + 10) }
        try Task.checkCancellation()
    }
    func waitUntilEntered() async throws {
        for _ in 0..<5000 {
            if lock.withLock({ entered }) { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw CoreClipboardFailure.unavailable
    }
    func release() { semaphore.signal() }
}
