import ApplicationCore
import CoreGraphics
import Domain
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreImageEditEncodingTests {
    @Test func explicitPNGEncodesOnlyRenderedPixelsAtActualSizeAndDoesNotCopySourceMetadataOrWriteResources() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let original = try CoreOCRAdapterFixture.image(["OWN ENCODER SOURCE"], width: 400, height: 100)
        let inputData = try #require(CFDataCreateMutable(nil, 0))
        let destination = try #require(CGImageDestinationCreateWithData(inputData, UTType.png.identifier as CFString, 1, nil))
        let sourceDescription = "SYNTHETIC ORIGINAL METADATA ONLY"
        CGImageDestinationAddImage(destination, original, [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: sourceDescription]] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let bytes = inputData as Data
        let before = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        let beforeProperties = try #require(CGImageSourceCopyPropertiesAtIndex(before, 0, nil) as? [CFString: Any])
        let beforePNG = try #require(beforeProperties[kCGImagePropertyPNGDictionary] as? [CFString: Any])
        #expect(beforePNG[kCGImagePropertyPNGDescription] as? String == sourceDescription)
        let saved = try await fixture.importFile(fixture.file("metadata-input.png", bytes), name: "Encoder input")
        let source = try CoreImageEditSourceLoader(resources: fixture.task.store).open(saved.content.reference,
            budget: .init(maximumPixels: 100_000, maximumDimension: 1000))
        let definition = try ImageEditDefinition(source: saved.content.reference, originalSize: source.normalizedSize,
            operations: [.crop(.init(x: 0, y: 0, width: 200, height: 80))])
        let rendered = try CoreImageEditRenderer().render(definition, input: source.input,
            budget: .init(maximumPixels: 100_000, maximumDimension: 1000))
        let encoded = try CoreImageEditEncoder().encode(rendered, format: .png)
        #expect(encoded.mediaType == "image/png" && encoded.fileExtension == "png" && encoded.pixelSize == definition.outputSize)
        let decodedSource = try #require(CGImageSourceCreateWithData(encoded.bytes as CFData, nil))
        let output = try #require(CGImageSourceCreateImageAtIndex(decodedSource, 0, nil))
        #expect(output.width == 200 && output.height == 80)
        let outputProperties = try #require(CGImageSourceCopyPropertiesAtIndex(decodedSource, 0, nil) as? [CFString: Any])
        Attachment.record(try PropertyListSerialization.data(fromPropertyList: beforeProperties, format: .xml, options: 0),
            named: "image-encoder-actual-input-properties.plist")
        Attachment.record(try PropertyListSerialization.data(fromPropertyList: outputProperties, format: .xml, options: 0),
            named: "image-encoder-actual-output-properties.plist")
        let outputPNG = outputProperties[kCGImagePropertyPNGDictionary] as? [CFString: Any]
        #expect(outputPNG?[kCGImagePropertyPNGDescription] == nil)
        #expect(outputProperties[kCGImagePropertyGPSDictionary] == nil)
        let outputIPTC = outputProperties[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
        #expect(outputIPTC?[kCGImagePropertyIPTCCaptionAbstract] == nil)
        assertTechnicalExif(outputProperties, width: 200, height: 80)
        let current = try fixture.task.store.openResource(.fixed(saved.content.reference))
        let resources = try fixture.task.store.listResources(limit: 10, after: nil)
        #expect(current.bytes == bytes && current.content == saved.content && resources.items.count == 1)
    }
    @Test(arguments: [false, true])
    func explicitEncodingDoesNotCarryRealSyntheticTIFFGPSOrExifCommentMarkers(jpeg: Bool) async throws {
        let format: ImageOutputEncoding = jpeg ? .jpeg(try .init(quality: 0.9,
            background: .init(red: 255, green: 255, blue: 255, alpha: 255))) : .png
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let image = try CoreOCRAdapterFixture.image([], width: 80, height: 60)
        let data = try #require(CFDataCreateMutable(nil, 0))
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 1, nil))
        let marker = "SYNTHETIC EXIF COMMENT ONLY"
        let properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: marker],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 1.25, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 2.5, kCGImagePropertyGPSLongitudeRef: "E"]
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let bytes = data as Data
        let before = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        let beforeProperties = try #require(CGImageSourceCopyPropertiesAtIndex(before, 0, nil) as? [CFString: Any])
        let beforeExif = try #require(beforeProperties[kCGImagePropertyExifDictionary] as? [CFString: Any])
        let beforeGPS = try #require(beforeProperties[kCGImagePropertyGPSDictionary] as? [CFString: Any])
        try #require(beforeExif[kCGImagePropertyExifUserComment] as? String == marker)
        try #require(beforeGPS[kCGImagePropertyGPSLatitude] as? Double == 1.25)
        try #require(beforeGPS[kCGImagePropertyGPSLongitude] as? Double == 2.5)
        let saved = try await fixture.importFile(fixture.file("own-sensitive-metadata.tiff", bytes), name: "Own synthetic metadata")
        let input = try fixture.task.store.openResourceVersion(saved.content.reference)
        let definition = try ImageEditDefinition(source: saved.content.reference, originalSize: .init(width: 80, height: 60),
            operations: [.crop(.init(x: 0, y: 0, width: 40, height: 30))])
        let output = try CoreImageEditRenderer().render(definition, input: input,
            budget: .init(maximumPixels: 100_000, maximumDimension: 1000))
        let encoded = try CoreImageEditEncoder().encode(output, format: format)
        let reopened = try #require(CGImageSourceCreateWithData(encoded.bytes as CFData, nil))
        let after = try #require(CGImageSourceCopyPropertiesAtIndex(reopened, 0, nil) as? [CFString: Any])
        Attachment.record(try PropertyListSerialization.data(fromPropertyList: beforeProperties, format: .xml, options: 0),
            named: "encoder-real-source-GPS-Exif-markers.plist")
        Attachment.record(try PropertyListSerialization.data(fromPropertyList: after, format: .xml, options: 0),
            named: "encoder-output-without-source-markers.plist")
        #expect(after[kCGImagePropertyGPSDictionary] == nil)
        let afterExif = after[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(afterExif?[kCGImagePropertyExifUserComment] == nil)
        if format == .png { assertTechnicalExif(after, width: 40, height: 30) }
        #expect(encoded.mediaType == format.mediaType)
        let decoded = try #require(CGImageSourceCreateImageAtIndex(reopened, 0, nil))
        #expect(decoded.width == 40 && decoded.height == 30)
        let unchanged = try fixture.task.store.openResource(.fixed(saved.content.reference))
        #expect(unchanged.bytes == bytes && unchanged.content == saved.content)
    }
    @Test func losslessPNGPreservesFullyTransparentAndPartiallyTransparentPixelsFromTheFixedSource() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let pixels = Data([0, 0, 0, 0, 64, 0, 0, 128, 0, 255, 0, 255])
        let provider = try #require(CGDataProvider(data: pixels as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try #require(CGImage(width: 3, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 12,
            space: space, bitmapInfo: .init(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let bytes = try CoreOCRAdapterFixture.png(image)
        let saved = try await fixture.importFile(fixture.file("transparent-source.png", bytes), name: "Transparent source")
        let input = try fixture.task.store.openResourceVersion(saved.content.reference)
        let plan = try ImageEditDefinition(source: saved.content.reference, originalSize: .init(width: 3, height: 1), operations: [])
        let rendered = try CoreImageEditRenderer().render(plan, input: input, budget: .init(maximumPixels: 100, maximumDimension: 10))
        let encoded = try CoreImageEditEncoder().encode(rendered, format: .png)
        let source = try #require(CGImageSourceCreateWithData(encoded.bytes as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let context = try #require(CGContext(data: nil, width: 3, height: 1, bitsPerComponent: 8, bytesPerRow: 12,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setBlendMode(.copy); context.draw(decoded, in: CGRect(x: 0, y: 0, width: 3, height: 1))
        let raw = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        #expect(raw[3] == 0 && raw[7] == 128 && raw[11] == 255)
        let original = try fixture.task.store.openResource(.fixed(saved.content.reference))
        #expect(original.bytes == bytes && encoded.mediaType == "image/png")
    }
    @Test func jpegExplicitBackgroundIsCompositedBeforeEncodingAndHasNoTransparentOutput() throws {
        let input = try CoreImageEditRendererTests.input(width: 3, height: 1,
            pixels: [0, 0, 0, 0, 64, 0, 0, 128, 0, 255, 0, 255])
        let plan = try ImageEditDefinition(source: input.content.reference, originalSize: .init(width: 3, height: 1), operations: [])
        let output = try CoreImageEditRenderer().render(plan, input: input, budget: .init(maximumPixels: 100, maximumDimension: 10))
        let background = ImageRGBA8(red: 20, green: 40, blue: 60, alpha: 255)
        let encoder = CoreImageEditEncoder(), before = try CoreImageEditRendererTests.rgba(output.image)
        let flattened = try encoder.flattenedImage(output.image, background: background)
        #expect(try CoreImageEditRendererTests.rgba(flattened) == [20, 40, 60, 255, 74, 20, 30, 255, 0, 255, 0, 255])
        let encoded = try encoder.encode(output, format: .jpeg(.init(quality: 1, background: background)))
        let source = try #require(CGImageSourceCreateWithData(encoded.bytes as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == 3 && decoded.height == 1)
        #expect(decoded.alphaInfo == .none || decoded.alphaInfo == .noneSkipLast || decoded.alphaInfo == .noneSkipFirst)
        #expect(try CoreImageEditRendererTests.rgba(output.image) == before)
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        Attachment.record(try PropertyListSerialization.data(fromPropertyList: properties, format: .xml, options: 0),
            named: "jpeg-actual-output-properties.plist")
    }
    @Test func jpegQualityIsActuallyConsumedAndTransparentPixelsUseTheChosenBackground() throws {
        let width = 64, height = 32
        let pixels = (0..<(width * height)).flatMap { value -> [UInt8] in
            if value % width < 32 { return [0, 0, 0, 0] }
            return [UInt8((value * 17) % 256), UInt8((value * 31) % 256), UInt8((value * 71) % 256), 255]
        }
        let input = try CoreImageEditRendererTests.input(width: width, height: height, pixels: pixels)
        let definition = try ImageEditDefinition(source: input.content.reference, originalSize: .init(width: width, height: height), operations: [])
        let output = try CoreImageEditRenderer().render(definition, input: input, budget: .init(maximumPixels: 3000, maximumDimension: 100))
        let background = ImageRGBA8(red: 255, green: 255, blue: 255, alpha: 255), encoder = CoreImageEditEncoder()
        let low = try encoder.encode(output, format: .jpeg(.init(quality: 0.1, background: background)))
        let high = try encoder.encode(output, format: .jpeg(.init(quality: 1, background: background)))
        #expect(low.bytes != high.bytes && low.bytes.count < high.bytes.count)
        let source = try #require(CGImageSourceCreateWithData(high.bytes as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let raster = try CoreImageEditRaster(image: decoded)
        let center = (16 * width + 16) * 4
        #expect(Array(raster.bytes[center..<(center + 4)]) == [255, 255, 255, 255])
        #expect(high.pixelSize == definition.outputSize && high.mediaType == "image/jpeg" && high.fileExtension == "jpeg")
    }
    private func assertTechnicalExif(_ properties: [CFString: Any], width: Int, height: Int) {
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let keys = Set(exif.keys.map { $0 as String })
        #expect(keys.isSubset(of: [kCGImagePropertyExifColorSpace as String, kCGImagePropertyExifPixelXDimension as String,
            kCGImagePropertyExifPixelYDimension as String]))
        #expect(exif[kCGImagePropertyExifPixelXDimension] as? Int == width)
        #expect(exif[kCGImagePropertyExifPixelYDimension] as? Int == height)
        #expect(exif[kCGImagePropertyExifColorSpace] as? Int == 1)
    }

}
