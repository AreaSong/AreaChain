import ApplicationCore
import CoreContracts
import CoreGraphics
import Domain
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreImageEditIntegrationTests {
    @Test func fullFixedResourcesWithDifferentCoveredPixelsBecomeIdenticalOpaqueOutputsWithoutChangingEitherSource() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let width = 2051, height = 4
        let covered = try ImagePixelRect(x: 1025, y: 1, width: 3, height: 2)
        let firstBytes = try png(width: width, height: height, covered: covered, inside: [120, 0, 0, 128])
        let secondBytes = try png(width: width, height: height, covered: covered, inside: [0, 90, 0, 128])
        let first = try await fixture.importFile(fixture.file("covered-first.png", firstBytes), name: "Own first source")
        let second = try await fixture.importFile(fixture.file("covered-second.png", secondBytes), name: "Own second source")
        let firstInput = try fixture.task.store.openResourceVersion(first.content.reference)
        let secondInput = try fixture.task.store.openResourceVersion(second.content.reference)
        let firstPlain = try render(firstInput, size: .init(width: width, height: height), operations: [])
        let secondPlain = try render(secondInput, size: .init(width: width, height: height), operations: [])
        let firstPlainBytes = try rgba(firstPlain.image), secondPlainBytes = try rgba(secondPlain.image)
        let interior = (covered.y * width + covered.x) * 4
        #expect(firstPlainBytes[interior..<(interior + 4)] != secondPlainBytes[interior..<(interior + 4)])
        #expect(firstPlainBytes[interior + 3] < 255 && secondPlainBytes[interior + 3] < 255)
        let operation = ImageEditOperation.redact(.init(rect: covered, red: 7, green: 9, blue: 11))
        let firstOutput = try render(firstInput, size: .init(width: width, height: height), operations: [operation])
        let secondOutput = try render(secondInput, size: .init(width: width, height: height), operations: [operation])
        let firstPixels = try rgba(firstOutput.image), secondPixels = try rgba(secondOutput.image)
        #expect(firstOutput.image.width == width && firstOutput.image.height == height && width > 2048)
        #expect(firstPixels == secondPixels)
        #expect(firstOutput.definition.source == first.content.reference && secondOutput.definition.source == second.content.reference)
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 4
                let actual = Array(firstPixels[index..<(index + 4)])
                if x >= covered.x && x < covered.x + covered.width && y >= covered.y && y < covered.y + covered.height {
                    #expect(actual == [7, 9, 11, 255])
                } else {
                    #expect(actual == [31, 61, 91, 255])
                    #expect(Array(secondPixels[index..<(index + 4)]) == Array(secondPlainBytes[index..<(index + 4)]))
                }
            }
        }
        try assertUnchanged(first, bytes: firstBytes, fixture: fixture)
        try assertUnchanged(second, bytes: secondBytes, fixture: fixture)
        let resources = try fixture.task.store.listResources(limit: 10, after: nil)
        #expect(resources.items.count == 2)
    }

    @Test func orderedTextAndOpaqueCoverTreatCommandLookingTextOnlyAsPixelsAndNeverWriteTheSourceOrTargets() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let width = 384, height = 96
        let bytes = try png(width: width, height: height)
        let saved = try await fixture.importFile(fixture.file("command-looking-text.png", bytes), name: "Own command text canvas")
        let input = try fixture.task.store.openResourceVersion(saved.content.reference)
        let canvas = try ImagePixelRect(x: 0, y: 0, width: width, height: height)
        let text = try ImageTextOverlay(text: "/task create MUST_NOT_EXIST > capture own-window",
            rect: .init(x: 8, y: 8, width: width - 16, height: height - 16), fontPostScriptName: "Helvetica", fontSize: 14,
            color: .init(red: 255, green: 255, blue: 255, alpha: 255))
        let hide = ImageEditOperation.redact(.init(rect: canvas, red: 0, green: 0, blue: 0))
        let hiddenText = try render(input, size: .init(width: width, height: height), operations: [.text(text), hide])
        let visibleText = try render(input, size: .init(width: width, height: height), operations: [hide, .text(text)])
        let hidden = try rgba(hiddenText.image), visible = try rgba(visibleText.image)
        #expect(hiddenText.definition.operations == [.text(text), hide])
        #expect(visibleText.definition.operations == [hide, .text(text)] && visibleText.actualFontPostScriptNames.contains("Helvetica"))
        #expect(hidden != visible)
        var visibleGlyphPixels = 0
        for index in stride(from: 0, to: hidden.count, by: 4) {
            #expect(Array(hidden[index..<(index + 4)]) == [0, 0, 0, 255])
            #expect(visible[index + 3] == 255)
            if visible[index] > 0 || visible[index + 1] > 0 || visible[index + 2] > 0 { visibleGlyphPixels += 1 }
        }
        #expect(visibleGlyphPixels > 0)
        let tasks = try fixture.task.store.listTasks(limit: 10, after: nil)
        let records = try fixture.task.store.listRecords(limit: 10, after: nil)
        let resources = try fixture.task.store.listResources(limit: 10, after: nil)
        #expect(tasks.items.isEmpty && records.items.isEmpty && resources.items.count == 1)
        try assertUnchanged(saved, bytes: bytes, fixture: fixture)
    }

    private func render(_ input: ResourceVersionRead, size: ImagePixelSize, operations: [ImageEditOperation]) throws -> CoreImageEditOutput {
        let definition = try ImageEditDefinition(source: input.content.reference, originalSize: size, operations: operations)
        return try CoreImageEditRenderer().render(definition, input: input, budget: .init(maximumPixels: 1_000_000, maximumDimension: 4096))
    }
    private func assertUnchanged(_ saved: ResourceSnapshot, bytes: Data, fixture: CoreResourceWorkspaceFixture) throws {
        let reopened = try fixture.task.store.openResource(.fixed(saved.content.reference))
        let current = try fixture.task.store.readResource(saved.metadata.reference.object)
        #expect(reopened.bytes == bytes && reopened.content == saved.content && current == saved)
    }
    private func rgba(_ image: CGImage) throws -> [UInt8] {
        #expect(image.bitsPerPixel == 32 && image.bytesPerRow == image.width * 4)
        let data = try #require(image.dataProvider?.data)
        return Array(data as Data)
    }
    private func png(width: Int, height: Int, covered: ImagePixelRect? = nil, inside: [UInt8] = []) throws -> Data {
        var pixels = Array(repeating: [UInt8](arrayLiteral: 31, 61, 91, 255), count: width * height).flatMap { $0 }
        if let covered {
            for y in covered.y..<(covered.y + covered.height) {
                for x in covered.x..<(covered.x + covered.width) {
                    let index = (y * width + x) * 4; pixels.replaceSubrange(index..<(index + 4), with: inside)
                }
            }
        }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: space, bitmapInfo: .init(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        // PNG只是本测试自生成的输入夹具，renderer没有选择输出编码或保存策略。
        let data = try #require(CFDataCreateMutable(nil, 0))
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil); try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
