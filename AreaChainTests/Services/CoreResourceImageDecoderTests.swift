import ApplicationCore
import CoreContracts
import CoreGraphics
import Domain
import Foundation
import ImageIO
import CryptoKit
import Testing
@testable import AreaChain

struct CoreResourceImageDecoderTests {
    private let budget = CoreImageRenderBudget(maximumPixels: 100_000, maximumDimension: 4_096)
    @Test(arguments: Array(UInt32(1)...UInt32(8)))
    func fullAndThumbnailUseTheSameFixedVersionNormalizedExtentAndEXIFPixels(orientation: UInt32) throws {
        let colors: [[UInt8]] = [[255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255],
            [255, 255, 0, 255], [255, 0, 255, 255], [0, 255, 255, 255]]
        let input = try CoreImageEditRendererTests.input(width: 2, height: 3, pixels: colors.flatMap { $0 }, orientation: orientation)
        let read = try previewRead(input)
        let decoder = CoreResourcePreviewDecoder(), metadata = try #require(try decoder.imageMetadata(read))
        let full = try CoreResourceImageDecoder().decodeForViewing(input, budget: budget)
        let expectedSize = try ImagePixelSize(width: orientation >= 5 ? 3 : 2, height: orientation >= 5 ? 2 : 3)
        #expect(metadata.source == input.content.reference && full.source == input.content.reference)
        #expect(metadata.pixelSize == expectedSize && full.pixelSize == expectedSize)
        #expect(metadata.originalOrientation == orientation && full.originalOrientation == orientation && metadata.frameCount == 1)
        guard case .image(let thumbnail) = try decoder.decode(read) else { Issue.record("Expected image preview"); return }
        #expect(thumbnail.width == expectedSize.width && thumbnail.height == expectedSize.height)
        let gold = [[0, 1, 2, 3, 4, 5], [1, 0, 3, 2, 5, 4], [5, 4, 3, 2, 1, 0], [4, 5, 2, 3, 0, 1],
            [0, 2, 4, 1, 3, 5], [4, 2, 0, 5, 3, 1], [5, 3, 1, 4, 2, 0], [1, 3, 5, 0, 2, 4]]
        let expected = gold[Int(orientation - 1)].flatMap { colors[$0] }
        #expect(full.image.width == 2 && full.image.height == 3)
        let editing = try CoreResourceImageDecoder().decodeRaster(input, budget: budget)
        #expect(try CoreImageEditRendererTests.rgba(editing.raster.image()) == expected)
        let canonicalThumb = try CoreImageEditRaster(image: thumbnail).image()
        #expect(try CoreImageEditRendererTests.rgba(canonicalThumb) == expected)
        try full.validateSource()
    }
    @Test func normalizedMetadataIsNotTheThumbnailSizeAndBudgetFailureNeverReturnsAnUpscaledPreview() throws {
        let input = try CoreImageEditRendererTests.input(width: 3_000, height: 2,
            pixels: Array(repeating: 255, count: 3_000 * 2 * 4), orientation: 6)
        let read = try previewRead(input), metadata = try #require(try CoreResourcePreviewDecoder().imageMetadata(read))
        let full = try CoreResourceImageDecoder().decodeForViewing(input, budget: budget)
        #expect(metadata.encodedSize.width == 3_000 && metadata.encodedSize.height == 2)
        #expect(metadata.pixelSize.width == 2 && metadata.pixelSize.height == 3_000)
        #expect(full.image.width == 3_000 && full.image.height == 2)
        #expect(full.encodedPixelSize.width == 3_000 && full.pixelSize.height == 3_000)
        guard case .image(let thumbnail) = try CoreResourcePreviewDecoder().decode(read) else { Issue.record("Expected bounded preview"); return }
        #expect(thumbnail.width <= 2_048 && thumbnail.height <= 2_048 && thumbnail.height > thumbnail.width)
        #expect(thumbnail.height != full.pixelSize.height)
        #expect(throws: CoreImageEditError.budget) {
            _ = try CoreResourceImageDecoder().decodeForViewing(input, budget: .init(maximumPixels: 1_000, maximumDimension: 4_096))
        }
    }
    @Test func displayP3RawProfileIsNotReplacedWithTheEditorWorkingSpaceDuringViewing() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let pixels: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 128, 64, 32, 255]
        let fixture = try encodedColorFixture(space: space, bits: 8, bytes: Data(pixels), bitmapInfo: .byteOrder32Big)
        try #require(fixture.raw.bitsPerComponent == 8)
        try #require(fixture.raw.colorSpace?.name == CGColorSpace.displayP3)
        try #require(fixture.properties[kCGImagePropertyProfileName] as? String == "Display P3")
        let viewed = try CoreResourceImageDecoder().decodeForViewing(fixture.input, budget: budget)
        let thumbnail = try previewImage(fixture.input)
        try recordColorFacts("viewer-display-p3-facts.json", raw: fixture.raw, viewed: viewed.image,
            thumbnail: thumbnail, properties: fixture.properties)
        #expect(viewed.image.width == 2 && viewed.image.height == 2 && viewed.originalOrientation == 1)
        #expect(viewed.image.colorSpace?.name == fixture.raw.colorSpace?.name)
        #expect(viewed.image.bitsPerComponent == fixture.raw.bitsPerComponent)
    }
    @Test func sixteenBitTIFFRawDepthIsNotReducedToTheEditorWorkingDepthDuringViewing() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let samples: [UInt16] = [65_535, 0, 0, 65_535, 0, 65_535, 0, 65_535, 0, 0, 65_535, 65_535, 1_025, 4_097, 32_769, 65_535]
        let bytes = samples.withUnsafeBytes { Data($0) }
        let fixture = try encodedColorFixture(space: space, bits: 16, bytes: bytes, bitmapInfo: .byteOrder16Little)
        try #require(fixture.raw.bitsPerComponent == 16)
        try #require(fixture.properties[kCGImagePropertyDepth] as? Int == 16)
        try #require(fixture.raw.colorSpace?.name == CGColorSpace.sRGB)
        let viewed = try CoreResourceImageDecoder().decodeForViewing(fixture.input, budget: budget)
        let thumbnail = try previewImage(fixture.input)
        try recordColorFacts("viewer-sixteen-bit-facts.json", raw: fixture.raw, viewed: viewed.image,
            thumbnail: thumbnail, properties: fixture.properties)
        #expect(viewed.image.width == 2 && viewed.image.height == 2 && viewed.originalOrientation == 1)
        #expect(viewed.image.bitsPerComponent == fixture.raw.bitsPerComponent)
        #expect(viewed.image.colorSpace?.name == fixture.raw.colorSpace?.name)
    }
    private func encodedColorFixture(space: CGColorSpace, bits: Int, bytes: Data,
                                     bitmapInfo: CGBitmapInfo) throws -> (input: ResourceVersionRead, raw: CGImage, properties: [CFString: Any]) {
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let image = try #require(CGImage(width: 2, height: 2, bitsPerComponent: bits, bitsPerPixel: bits * 4, bytesPerRow: bits,
            space: space, bitmapInfo: .init(rawValue: bitmapInfo.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let data = NSMutableData(), destination = try #require(CGImageDestinationCreateWithData(data, "public.tiff" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 1] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let encoded = data as Data, source = try #require(CGImageSourceCreateWithData(encoded as CFData, nil))
        let raw = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let reference = ContentVersionRef(object: .init(library: .fresh(), object: .fresh()), contentRevision: .fresh())
        let content = try ResourceContentVersion(reference: reference, filename: "own-color-depth.tiff", mediaType: "image/tiff", byteCount: encoded.count,
            digest: SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined())
        return (.init(content: content, source: ViewerColorFixtureBytes(bytes: encoded)), raw, properties)
    }
    private func recordColorFacts(_ name: String, raw: CGImage, viewed: CGImage, thumbnail: CGImage, properties: [CFString: Any]) throws {
        let facts: [String: Any] = ["rawProfile": (raw.colorSpace?.name as String?) ?? "nil", "rawBPC": raw.bitsPerComponent,
            "rawBPP": raw.bitsPerPixel, "profileMetadata": (properties[kCGImagePropertyProfileName] as? String) ?? "nil",
            "depthMetadata": (properties[kCGImagePropertyDepth] as? Int) ?? 0,
            "viewProfile": (viewed.colorSpace?.name as String?) ?? "nil", "viewBPC": viewed.bitsPerComponent,
            "rawSize": [raw.width, raw.height], "viewSize": [viewed.width, viewed.height],
            "thumbnailProfile": (thumbnail.colorSpace?.name as String?) ?? "nil", "thumbnailBPC": thumbnail.bitsPerComponent,
            "thumbnailSize": [thumbnail.width, thumbnail.height]]
        Attachment.record(try JSONSerialization.data(withJSONObject: facts, options: [.sortedKeys]), named: name)
    }
    private func previewImage(_ input: ResourceVersionRead) throws -> CGImage {
        guard case .image(let image) = try CoreResourcePreviewDecoder().decode(previewRead(input)) else {
            Issue.record("Expected image thumbnail"); throw CoreResourcePreviewError.corrupt
        }
        return image
    }
    private func previewRead(_ input: ResourceVersionRead) throws -> ResourceRead {
        let time = try Instant(Date(timeIntervalSince1970: 10))
        let metadata = try ResourceMetadata(reference: .init(object: input.content.reference.object, revision: .fresh()),
            name: "Own fixed viewer image", notes: "", createdAt: time, modifiedAt: time)
        let bytes = try input.source.read(offset: 0, maximumByteCount: input.content.byteCount)
        return try .init(snapshot: .init(metadata: metadata, content: input.content), content: input.content, bytes: bytes)
    }
}

private struct ViewerColorFixtureBytes: ResourceByteSource {
    let bytes: Data
    var byteCount: Int { bytes.count }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        guard offset >= 0, offset <= bytes.count, maximumByteCount > 0 else { throw CoreImageEditError.invalidSource }
        return bytes.subdata(in: offset..<(offset + min(maximumByteCount, bytes.count - offset)))
    }
}
