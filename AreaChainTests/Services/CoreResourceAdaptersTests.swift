import ApplicationCore
import CoreContracts
import CoreGraphics
import CryptoKit
import Domain
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AreaChain

@Suite(.serialized)
struct CoreResourceAdaptersTests {
    @Test func sourceReadsOnlyItsExplicitTemporaryRootAndNeverUsesTheFilenameAsADestination() throws {
        let f = try ResourceAdapterFiles(); defer { f.close() }
        let file = f.allowed.appendingPathComponent("name with spaces.txt")
        try Data("synthetic text".utf8).write(to: file)
        let value = try CoreResourceSourceReader(root: f.allowed).readInline(file)
        #expect(value.filename == "name with spaces.txt" && value.data == Data("synthetic text".utf8))
        let outside = f.root.appendingPathComponent("outside.txt")
        try Data("self-generated outside bytes".utf8).write(to: outside)
        #expect(throws: CoreResourceSourceError.outsideRoot) { try CoreResourceSourceReader(root: f.allowed).open(outside) }
    }

    @Test func sourceRejectsLeafLinksDirectoryLinksAndHardlinks() throws {
        let f = try ResourceAdapterFiles(); defer { f.close() }
        let outside = f.root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let file = outside.appendingPathComponent("own.txt"); try Data("synthetic".utf8).write(to: file)
        let leaf = f.allowed.appendingPathComponent("leaf.txt"), parent = f.allowed.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: leaf, withDestinationURL: file)
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: outside)
        let reader = CoreResourceSourceReader(root: f.allowed)
        #expect(throws: (any Error).self) { try reader.open(leaf) }
        #expect(throws: (any Error).self) { try reader.open(parent.appendingPathComponent("own.txt")) }
        let hard = f.allowed.appendingPathComponent("hard.txt")
        try FileManager.default.linkItem(at: file, to: hard)
        #expect(throws: CoreResourceSourceError.unsafeSource) { try reader.open(hard) }
    }

    @Test func pinnedDescriptorRejectsSameLengthMutationAndClosedReads() throws {
        let f = try ResourceAdapterFiles(); defer { f.close() }
        let file = f.allowed.appendingPathComponent("pinned.txt"); try Data("AAAA".utf8).write(to: file)
        let source = try CoreResourceSourceReader(root: f.allowed).open(file)
        #expect(try source.read(offset: 0, maximumByteCount: 4) == Data("AAAA".utf8))
        let handle = try FileHandle(forWritingTo: file); try handle.write(contentsOf: Data("BBBB".utf8)); try handle.close()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
        #expect(throws: CoreResourceSourceError.changed) { try source.read(offset: 0, maximumByteCount: 4) }
        source.close()
        #expect(throws: CoreResourceSourceError.unavailable) { try source.read(offset: 0, maximumByteCount: 4) }
    }

    @Test func largeSourceRemainsStreamableWhileInlineReadingIsExplicitlyBounded() throws {
        let f = try ResourceAdapterFiles(); defer { f.close() }
        let file = f.allowed.appendingPathComponent("large.bin")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        let count = ResourceStageInput.maximumInlineByteCount + 1
        try handle.truncate(atOffset: UInt64(count)); try handle.close()
        let reader = CoreResourceSourceReader(root: f.allowed), source = try reader.open(file)
        defer { source.close() }
        #expect(source.byteCount == count)
        #expect(try source.read(offset: 0, maximumByteCount: count).count == 1024 * 1024)
        #expect(try source.read(offset: count - 1, maximumByteCount: 100).count == 1)
        #expect(try source.read(offset: count, maximumByteCount: 1).isEmpty)
        #expect(throws: CoreResourceSourceError.inlineBudget) { try reader.readInline(file) }
    }

    @Test func inlineDecoderUsesOnlyOwnBytesForImagePDFTextAndUnsupportedFileCapabilities() throws {
        let image = try Self.image()
        let visual = try CoreResourcePreviewDecoder().decode(Self.read(image, filename: "../../display-only.png", mediaType: "image/png"))
        guard case .image(let rendered) = visual else { Issue.record("expected image"); return }
        #expect(rendered.width > 0 && rendered.height > 0)
        let pdf = try Self.pdf()
        guard case .pdf(let page, let number, let count) = try CoreResourcePreviewDecoder().decode(
            Self.read(pdf, filename: "own.pdf", mediaType: "application/pdf"), page: 2) else { Issue.record("expected PDF page"); return }
        #expect(page.width > 0 && number == 2 && count == 2)
        #expect(throws: CoreResourcePreviewError.invalidPage) {
            try CoreResourcePreviewDecoder().decode(Self.read(pdf, filename: "own.pdf", mediaType: "application/pdf"), page: 3)
        }
        guard case .text(let text) = try CoreResourcePreviewDecoder().decode(Self.read(Data("own text".utf8))) else {
            Issue.record("expected bounded plain text"); return
        }
        #expect(text == "own text")
        guard case .metadataOnly = try CoreResourcePreviewDecoder().decode(Self.read(Data([0, 1, 2, 3]))) else {
            Issue.record("binary file must not be externally executed"); return
        }
    }

    @Test func decoderRejectsCorruptionAndPrivateIntentAndDistinguishesLargeFromMissingInlineBytes() throws {
        let original = try Self.read(Data("AAAA".utf8))
        let changed = ResourceRead(snapshot: original.snapshot, content: original.content, bytes: Data("BBBB".utf8))
        #expect(throws: CoreResourcePreviewError.corrupt) { try CoreResourcePreviewDecoder().decode(changed) }
        let privateRead = try Self.read(Data("private intent".utf8), protection: .private)
        #expect(throws: ResourceValidation.unsupportedProtection) { try CoreResourcePreviewDecoder().decode(privateRead) }
        let missing = ResourceRead(snapshot: original.snapshot, content: original.content, bytes: nil)
        #expect(throws: CoreResourcePreviewError.corrupt) { try CoreResourcePreviewDecoder().decode(missing) }
        let object = original.snapshot.metadata.reference.object
        let large = try ResourceContentVersion(reference: .init(object: object, contentRevision: .fresh()), filename: "large.bin",
            mediaType: "application/octet-stream", byteCount: ResourceStageInput.maximumInlineByteCount + 1, digest: String(repeating: "a", count: 64))
        let snapshot = try ResourceSnapshot(metadata: original.snapshot.metadata, content: large)
        guard case .metadataOnly = try CoreResourcePreviewDecoder().decode(.init(snapshot: snapshot, content: large, bytes: nil)) else {
            Issue.record("large verified stream is not a missing/empty file"); return
        }
    }

    private static func read(_ bytes: Data, filename: String = "own.bin", mediaType: String = "application/octet-stream",
                             protection: ResourceProtection = .ordinary) throws -> ResourceRead {
        let object = ObjectRef(library: .fresh(), object: .fresh()), now = try Instant(Date())
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: "Synthetic", notes: "own notes",
            createdAt: now, modifiedAt: now, protection: protection)
        let content = try ResourceContentVersion(reference: .init(object: object, contentRevision: .fresh()), filename: filename,
            mediaType: mediaType, byteCount: bytes.count, digest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        return try .init(snapshot: .init(metadata: metadata, content: content), content: content, bytes: bytes)
    }
    private static func image() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let image = try #require(context.makeImage()), data = try #require(CFDataCreateMutable(nil, 0))
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil); try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
    private static func pdf() throws -> Data {
        let data = try #require(CFDataCreateMutable(nil, 0)), consumer = try #require(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for index in 0..<2 {
            context.beginPDFPage(nil); context.setFillColor(CGColor(gray: CGFloat(index), alpha: 1))
            context.fill(box); context.endPDFPage()
        }
        context.closePDF(); return data as Data
    }
}

private struct ResourceAdapterFiles {
    let root: URL
    let allowed: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("AreaChain-Resource-Adapters-" + UUID().uuidString)
        allowed = root.appendingPathComponent("allowed")
        try FileManager.default.createDirectory(at: allowed, withIntermediateDirectories: true)
    }
    func close() { try? FileManager.default.removeItem(at: root) }
}
