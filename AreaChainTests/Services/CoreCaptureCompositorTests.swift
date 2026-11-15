import CoreGraphics
import Foundation
import Testing
@testable import AreaChain

struct CoreCaptureCompositorTests {
    @Test func mixedDensityNegativeCoordinatesAndGapsHaveExactPixelsAndOriginalSamplingFacts() throws {
        let fixture = try CaptureGeometryFixture()
        let result = try CoreCaptureCompositor().compose(region: fixture.region,
            sources: fixture.sources, limits: fixture.limits)
        #expect(result.image.width == 10 && result.image.height == 4 && result.outputPixelsPerPoint == 2)
        #expect(try fixture.pixel(result.image, x: 0, y: 0) == [255, 0, 0, 255])
        #expect(try fixture.pixel(result.image, x: 2, y: 0) == [0, 255, 0, 255])
        #expect(try fixture.pixel(result.image, x: 0, y: 3) == [0, 0, 255, 255])
        #expect(try fixture.pixel(result.image, x: 3, y: 3) == [255, 255, 0, 255])
        #expect(try fixture.pixel(result.image, x: 4, y: 1) == [0, 0, 0, 0])
        #expect(try fixture.pixel(result.image, x: 5, y: 2) == [0, 0, 0, 0])
        #expect(try fixture.pixel(result.image, x: 6, y: 0) == [0, 255, 255, 255])
        #expect(result.pieces.count == 2)
        let first = result.pieces[0], second = result.pieces[1]
        #expect(first.sourceScaleX == 1 && first.sourceScaleY == 1 && first.transform.a == 2)
        #expect(second.sourceScaleX == 2 && second.sourceScaleY == 2 && second.transform.a == 1)
        #expect(first.sourceRect == CGRect(x: 0, y: 0, width: 2, height: 2))
        #expect(second.outputRect == CGRect(x: 6, y: 0, width: 4, height: 4))
        #expect(CGPoint(x: 4, y: 4).applying(second.transform) == CGPoint(x: 10, y: 4))
    }

    @Test func croppedRegionMapsOnlyTheSelectedSourcePixels() throws {
        let fixture = try CaptureGeometryFixture()
        let result = try CoreCaptureCompositor().compose(region: CGRect(x: -1, y: 0, width: 1, height: 1),
            sources: fixture.sources, limits: fixture.limits)
        #expect(result.image.width == 1 && result.image.height == 1 && result.pieces.count == 1)
        #expect(try fixture.pixel(result.image, x: 0, y: 0) == [255, 255, 0, 255])
        #expect(result.pieces[0].sourceRect == CGRect(x: 1, y: 1, width: 1, height: 1))
        #expect(CGPoint(x: 1, y: 1).applying(result.pieces[0].transform) == .zero)
    }

    @Test func clippedSourcesKeepTheOriginalDisplayPixelCoordinatesAndMixedDensityCanvas() throws {
        let fixture = try CaptureGeometryFixture(), region = CGRect(x: -1, y: 0, width: 3, height: 1)
        let first = fixture.sources[0], second = fixture.sources[1]
        let yellow = try #require(first.image.cropping(to: CGRect(x: 1, y: 1, width: 1, height: 1)))
        let cyan = try #require(second.image.cropping(to: CGRect(x: 0, y: 2, width: 2, height: 2)))
        let result = try CoreCaptureCompositor().compose(region: region, clippedSources: [
            .init(surface: first.surface, captureBounds: CGRect(x: -1, y: 0, width: 1, height: 1), image: yellow),
            .init(surface: second.surface, captureBounds: CGRect(x: 1, y: 0, width: 1, height: 1), image: cyan)
        ], limits: fixture.limits)
        #expect(result.image.width == 6 && result.image.height == 2 && result.outputPixelsPerPoint == 2)
        #expect(try fixture.pixel(result.image, x: 0, y: 0) == [255, 255, 0, 255])
        #expect(try fixture.pixel(result.image, x: 2, y: 0) == [0, 0, 0, 0])
        #expect(try fixture.pixel(result.image, x: 4, y: 0) == [0, 255, 255, 255])
        #expect(result.pieces[0].sourceRect == CGRect(x: 1, y: 1, width: 1, height: 1))
        #expect(result.pieces[1].sourceRect == CGRect(x: 0, y: 2, width: 2, height: 2))
        #expect(CGPoint(x: 1, y: 1).applying(result.pieces[0].transform) == .zero)
        #expect(CGPoint(x: 0, y: 2).applying(result.pieces[1].transform) == CGPoint(x: 4, y: 0))
        #expect(result.pieces[0].sourceScaleX == 1 && result.pieces[1].sourceScaleX == 2)
    }

    @Test func fractionalCropUsesCeilImageExtentAndPreservesVerticalOffsetAndTransparentEdges() throws {
        let fixture = try CaptureGeometryFixture(), first = fixture.sources[0], second = fixture.sources[1]
        let moved = CoreCaptureSurface(id: second.surface.id, bounds: CGRect(x: 1, y: 0, width: 2, height: 2),
            pixelWidth: 4, pixelHeight: 4, generation: second.surface.generation)
        let cyan = try #require(second.image.cropping(to: CGRect(x: 0, y: 0, width: 2, height: 2)))
        let result = try CoreCaptureCompositor().compose(region: CGRect(x: -1.5, y: -0.5, width: 3.5, height: 1.5), clippedSources: [
            .init(surface: first.surface, captureBounds: CGRect(x: -1.5, y: -0.5, width: 1.5, height: 1.5), image: first.image),
            .init(surface: moved, captureBounds: CGRect(x: 1, y: 0, width: 1, height: 1), image: cyan)
        ], limits: fixture.limits)
        #expect(result.image.width == 7 && result.image.height == 3)
        #expect(try fixture.pixel(result.image, x: 0, y: 0) == [255, 0, 0, 255])
        #expect(try fixture.pixel(result.image, x: 2, y: 2) == [255, 255, 0, 255])
        #expect(try fixture.pixel(result.image, x: 3, y: 1) == [0, 0, 0, 0])
        #expect(try fixture.pixel(result.image, x: 5, y: 0) == [0, 0, 0, 0])
        #expect(try fixture.pixel(result.image, x: 5, y: 1) == [0, 255, 255, 255])
        #expect(result.pieces[0].sourceRect == CGRect(x: 0.5, y: 0.5, width: 1.5, height: 1.5))
        #expect(result.pieces[1].outputRect == CGRect(x: 5, y: 1, width: 2, height: 2))
        #expect(CGPoint(x: 0.5, y: 0.5).applying(result.pieces[0].transform) == .zero)
        #expect(result.pieces[0].sourceScaleX == 1 && result.pieces[1].sourceScaleX == 2)
    }

    @Test func clippedImageCannotLieAboutItsResolutionCoverageOrOriginalDisplay() throws {
        let fixture = try CaptureGeometryFixture(), first = fixture.sources[0]
        let pixel = try #require(first.image.cropping(to: CGRect(x: 1, y: 1, width: 1, height: 1)))
        #expect(throws: CoreCaptureError.invalidResult) {
            try CoreCaptureCompositor().compose(region: first.surface.bounds, clippedSources: [
                .init(surface: first.surface, captureBounds: first.surface.bounds, image: pixel)
            ], limits: fixture.limits)
        }
        #expect(throws: CoreCaptureError.invalidResult) {
            try CoreCaptureCompositor().compose(region: first.surface.bounds, clippedSources: [
                .init(surface: first.surface, captureBounds: CGRect(x: -1, y: 0, width: 1, height: 1), image: pixel)
            ], limits: fixture.limits)
        }
        #expect(throws: CoreCaptureError.invalidResult) {
            try CoreCaptureCompositor().compose(region: first.surface.bounds, clippedSources: [
                .init(surface: first.surface, captureBounds: CGRect(x: -3, y: -1, width: 2, height: 2), image: first.image)
            ], limits: fixture.limits)
        }
    }

    @Test func budgetRejectsInsteadOfDownsamplingAndSourceOrderDoesNotMoveDisplays() throws {
        let fixture = try CaptureGeometryFixture()
        #expect(throws: CoreCaptureError.budget) {
            try CoreCaptureCompositor().compose(region: fixture.region, sources: fixture.sources,
                limits: .init(maximumPixels: 39, maximumDimension: 10))
        }
        let forward = try CoreCaptureCompositor().compose(region: fixture.region,
            sources: fixture.sources, limits: fixture.limits)
        let reversed = try CoreCaptureCompositor().compose(region: fixture.region,
            sources: fixture.sources.reversed(), limits: fixture.limits)
        let forwardData = try #require(forward.image.dataProvider?.data)
        let reversedData = try #require(reversed.image.dataProvider?.data)
        #expect(forwardData as Data == reversedData as Data)
    }
}

private struct CaptureGeometryFixture {
    let region = CGRect(x: -2, y: -1, width: 5, height: 2)
    let limits = CoreCaptureLimits(maximumPixels: 100, maximumDimension: 20)
    let sources: [CoreCaptureSurfaceImage]
    init() throws {
        let first = CoreCaptureSurface(id: 1, bounds: CGRect(x: -2, y: -1, width: 2, height: 2),
            pixelWidth: 2, pixelHeight: 2, generation: UUID())
        let second = CoreCaptureSurface(id: 2, bounds: CGRect(x: 1, y: -1, width: 2, height: 2),
            pixelWidth: 4, pixelHeight: 4, generation: UUID())
        let colors: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 0, 255]
        let image = try Self.image(width: 2, height: 2, bytes: colors)
        let cyan = try Self.image(width: 4, height: 4, bytes: Array(repeating: [UInt8](arrayLiteral: 0, 255, 255, 255), count: 16).flatMap { $0 })
        sources = [.init(surface: first, image: image), .init(surface: second, image: cyan)]
    }
    func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let data = try #require(image.dataProvider?.data)
        let bytes = data as Data, offset = y * image.bytesPerRow + x * 4
        return Array(bytes[offset..<(offset + 4)])
    }
    private static func image(width: Int, height: Int, bytes: [UInt8]) throws -> CGImage {
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
}
