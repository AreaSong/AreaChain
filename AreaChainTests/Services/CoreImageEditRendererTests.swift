import ApplicationCore
import CoreContracts
import CoreGraphics
import CryptoKit
import Domain
import Foundation
import ImageIO
import Testing
@testable import AreaChain

@Suite(.serialized)
struct CoreImageEditRendererTests {
    private let budget = CoreImageRenderBudget(maximumPixels: 100_000, maximumDimension: 4_096)
    private static let colors: [[UInt8]] = [
        [255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255],
        [255, 255, 0, 255], [255, 0, 255, 255], [0, 255, 255, 255]
    ]

    @Test(arguments: Array(UInt32(1)...UInt32(8)))
    func completeDecodeNormalizesEveryEXIFDirectionAtOriginalPixelSize(orientation: UInt32) throws {
        let input = try Self.input(width: 2, height: 3, pixels: Self.colors.flatMap { $0 }, orientation: orientation)
        let size = try ImagePixelSize(width: orientation >= 5 ? 3 : 2, height: orientation >= 5 ? 2 : 3)
        let definition = try ImageEditDefinition(source: input.content.reference, originalSize: size, operations: [])
        let output = try CoreImageEditRenderer().render(definition, input: input, budget: budget)
        #expect(output.originalOrientation == orientation && output.image.width == size.width && output.image.height == size.height)
        let gold: [[Int]] = [
            [0, 1, 2, 3, 4, 5], [1, 0, 3, 2, 5, 4], [5, 4, 3, 2, 1, 0], [4, 5, 2, 3, 0, 1],
            [0, 2, 4, 1, 3, 5], [4, 2, 0, 5, 3, 1], [5, 3, 1, 4, 2, 0], [1, 3, 5, 0, 2, 4]
        ]
        #expect(try Self.rgba(output.image) == gold[Int(orientation - 1)].flatMap { Self.colors[$0] })
        #expect(output.definition == definition && output.workingPixelFormat == "sRGB8-premultiplied-RGBA")
    }

    @Test func cropAndClockwiseRotationUseTheCurrentCanvasAndOrderChangesTheRealPixels() throws {
        let input = try Self.input(width: 2, height: 3, pixels: Self.colors.flatMap { $0 })
        let size = try ImagePixelSize(width: 2, height: 3), crop = try ImagePixelRect(x: 0, y: 0, width: 2, height: 2)
        let first = try ImageEditDefinition(source: input.content.reference, originalSize: size, operations: [.crop(crop), .rotateClockwise90])
        let second = try ImageEditDefinition(source: input.content.reference, originalSize: size, operations: [.rotateClockwise90, .crop(crop)])
        let a = try CoreImageEditRenderer().render(first, input: input, budget: budget)
        let b = try CoreImageEditRenderer().render(second, input: input, budget: budget)
        #expect(a.image.width == 2 && a.image.height == 2 && b.image.width == 2 && b.image.height == 2)
        #expect(try Self.rgba(a.image) == [2, 0, 3, 1].flatMap { Self.colors[$0] })
        #expect(try Self.rgba(b.image) == [4, 2, 5, 3].flatMap { Self.colors[$0] })
        let four = try ImageEditDefinition(source: input.content.reference, originalSize: size,
            operations: Array(repeating: .rotateClockwise90, count: 4))
        #expect(try Self.rgba(CoreImageEditRenderer().render(four, input: input, budget: budget).image) == Self.colors.flatMap { $0 })
    }

    @Test func completeImageDecodeDoesNotUseThePreviewThumbnailLimit() throws {
        var pixels = Array(repeating: UInt8(255), count: 3_000 * 4)
        pixels.replaceSubrange(0..<4, with: Self.colors[0]); pixels.replaceSubrange((pixels.count - 4)..<pixels.count, with: Self.colors[2])
        let input = try Self.input(width: 3_000, height: 1, pixels: pixels)
        let definition = try ImageEditDefinition(source: input.content.reference, originalSize: .init(width: 3_000, height: 1), operations: [])
        let output = try CoreImageEditRenderer().render(definition, input: input, budget: budget)
        #expect(output.image.width == 3_000 && output.image.height == 1)
        #expect(try Self.rgba(output.image) == pixels)
    }

    @Test func bilingualTextAndRightArrowHaveReadableUprightContentAtDeclaredPositions() throws {
        let width = 500, height = 180
        let input = try Self.input(width: width, height: height, pixels: Array(repeating: 255, count: width * height * 4))
        let black = ImageRGBA8(red: 0, green: 0, blue: 0, alpha: 255)
        let english = try ImageTextOverlay(text: "EDIT PIPELINE", rect: .init(x: 16, y: 12, width: 468, height: 32),
            fontPostScriptName: "Menlo-Regular", fontSize: 24, color: black)
        let chinese = try ImageTextOverlay(text: "图片编辑：文字与箭头", rect: .init(x: 16, y: 54, width: 468, height: 36),
            fontPostScriptName: "PingFangSC-Regular", fontSize: 24, color: black)
        let arrow = try ImageArrowOverlay(start: .init(x: 32, y: 132), end: .init(x: 240, y: 132),
            strokeWidth: 8, headLength: 24, headWidth: 28, color: .init(red: 0, green: 64, blue: 255, alpha: 255))
        let definition = try ImageEditDefinition(source: input.content.reference, originalSize: .init(width: width, height: height),
            operations: [.text(english), .text(chinese), .arrow(arrow)])
        let output = try CoreImageEditRenderer().render(definition, input: input, budget: budget), rgba = try Self.rgba(output.image)
        #expect(Self.darkPixels(rgba, width: width, rect: english.rect) > 100)
        #expect(Self.darkPixels(rgba, width: width, rect: chinese.rect) > 100)
        for x in [90, 232] { #expect(Array(rgba[(132 * width + x) * 4..<(132 * width + x + 1) * 4]) == [0, 64, 255, 255]) }
        for point in [(90, 48), (25, 132), (245, 132)] {
            let index = (point.1 * width + point.0) * 4
            #expect(Array(rgba[index..<(index + 4)]) == [255, 255, 255, 255])
        }
        let data = NSMutableData(), destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, output.image, nil); try #require(CGImageDestinationFinalize(destination))
        Attachment.record(data as Data, named: "bilingual-text-and-right-arrow.png")
        Attachment.record(try JSONSerialization.data(withJSONObject: ["actualFonts": output.actualFontPostScriptNames,
            "canvas": [width, height], "sourceOrientation": output.originalOrientation, "workingPixels": output.workingPixelFormat,
            "english": english.text, "chinese": chinese.text, "arrowStart": [32, 132], "arrowEnd": [240, 132]], options: [.sortedKeys]),
            named: "bilingual-text-and-right-arrow-facts.json")
    }

    @Test func incorrectFixedVersionCanvasAndBudgetAreErrorsRatherThanEmptyImages() throws {
        let input = try Self.input(width: 2, height: 3, pixels: Self.colors.flatMap { $0 })
        let wrong = try ImageEditDefinition(source: .init(object: input.content.reference.object, contentRevision: .fresh()),
            originalSize: .init(width: 2, height: 3), operations: [])
        #expect(throws: CoreImageEditError.invalidSource) { _ = try CoreImageEditRenderer().render(wrong, input: input, budget: budget) }
        let mismatch = try ImageEditDefinition(source: input.content.reference, originalSize: .init(width: 1, height: 1), operations: [])
        #expect(throws: CoreImageEditError.dimensionsMismatch) { _ = try CoreImageEditRenderer().render(mismatch, input: input, budget: budget) }
        let definition = try ImageEditDefinition(source: input.content.reference, originalSize: .init(width: 2, height: 3), operations: [])
        #expect(throws: CoreImageEditError.budget) {
            _ = try CoreImageEditRenderer().render(definition, input: input, budget: .init(maximumPixels: 5, maximumDimension: 100))
        }
    }

    private static func darkPixels(_ pixels: [UInt8], width: Int, rect: ImagePixelRect) -> Int {
        var count = 0
        for y in rect.y..<(rect.y + rect.height) {
            for x in rect.x..<(rect.x + rect.width) {
                let index = (y * width + x) * 4
                if pixels[index] < 200 && pixels[index + 1] < 200 && pixels[index + 2] < 200 { count += 1 }
            }
        }
        return count
    }
    private static func input(width: Int, height: Int, pixels: [UInt8], orientation: UInt32 = 1) throws -> ResourceVersionRead {
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: .init(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.tiff" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation: orientation]] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let bytes = data as Data, source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        try #require(properties[kCGImagePropertyPixelWidth] as? Int == width && properties[kCGImagePropertyPixelHeight] as? Int == height)
        try #require((properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value == orientation)
        let reference = ContentVersionRef(object: .init(library: .fresh(), object: .fresh()), contentRevision: .fresh())
        let content = try ResourceContentVersion(reference: reference, filename: "synthetic.tiff", mediaType: "image/tiff", byteCount: bytes.count,
            digest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        return .init(content: content, source: ImageEditTestBytes(bytes: bytes))
    }
    private static func rgba(_ image: CGImage) throws -> [UInt8] {
        try #require(image.bytesPerRow == image.width * 4 && image.bitsPerPixel == 32)
        return Array(try #require(image.dataProvider?.data) as Data)
    }
}

private struct ImageEditTestBytes: ResourceByteSource {
    let bytes: Data
    var byteCount: Int { bytes.count }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        guard offset >= 0, offset <= bytes.count, maximumByteCount > 0 else { throw CoreImageEditError.invalidSource }
        return bytes.subdata(in: offset..<(offset + min(maximumByteCount, bytes.count - offset)))
    }
}
