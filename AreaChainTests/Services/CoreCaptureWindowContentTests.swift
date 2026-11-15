import ApplicationCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCaptureWindowContentTests {
    @Test func nonzeroContentOriginDoesNotBorrowTheOuterFrameExtentAndPersistsTheActualNativeGeometry() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let window = CoreCaptureWindow(id: 99, processID: 123, bounds: CGRect(x: 5, y: 6, width: 100, height: 100), generation: UUID())
        let input = try image(width: 160, height: 160)
        let result = try CoreCaptureCompositor().compose(windowContent: .init(window: window,
            contentRect: CGRect(x: 17, y: 23, width: 80, height: 80), nativeScale: 2, image: input),
            limits: .init(maximumPixels: 100_000, maximumDimension: 1000))
        try diagnose("window-integer", input: input, output: result.image)
        #expect(result.image.width == 160 && result.image.height == 160 && result.outputPixelsPerPoint == 2)
        #expect(try pixel(result.image, x: 0, y: 0) == [255, 0, 0, 255])
        let piece = try #require(result.pieces.first)
        #expect(piece.sourceRect == CGRect(x: 0, y: 0, width: 160, height: 160) && piece.outputRect == piece.sourceRect)
        #expect(piece.coordinateSpace == .sourcePixelsTopLeft && piece.transform == .identity && piece.sourceScaleX == 2)
        let request = CoreCaptureRequest(id: UUID(), target: .window(window), policy: .init(), origin: .platform)
        let bridge = CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library)
        let prepared = try await bridge.prepare(.init(request: request, frames: [result]), name: "Native content geometry")
        let journal = try #require(prepared.first)
        guard case .create(let saved) = journal.request.mutation else { Issue.record("expected captured resource"); return }
        let capture = try #require(saved.content.capture)
        #expect(capture.pixelWidth == 160 && capture.pixelHeight == 160 && capture.outputPixelsPerPoint == 2)
        #expect(capture.pieces[0].sourceRect.width == 160 && capture.pieces[0].sourceScaleX == 2)
        #expect(capture.pieces[0].sourceToOutput.a == 1 && capture.pieces[0].sourceToOutput.d == 1)
    }

    @Test func fractionalContentUsesExactNativeSpanAndTransparentTailRatherThanAnOuterFrameScale() throws {
        let window = CoreCaptureWindow(id: 99, processID: 123, bounds: CGRect(x: 0, y: 0, width: 100, height: 100), generation: UUID())
        let input = try image(width: 3, height: 2)
        let result = try CoreCaptureCompositor().compose(windowContent: .init(window: window,
            contentRect: CGRect(x: 500, y: -40, width: 1.25, height: 1), nativeScale: 2, image: input),
            limits: .init(maximumPixels: 100, maximumDimension: 10))
        try diagnose("window-fraction", input: input, output: result.image)
        #expect(result.image.width == 3 && result.image.height == 2 && result.outputPixelsPerPoint == 2)
        let piece = try #require(result.pieces.first)
        #expect(piece.sourceRect == CGRect(x: 0, y: 0, width: 2.5, height: 2) && piece.outputRect == piece.sourceRect)
        #expect(piece.transform == .identity && piece.sourceScaleX == 2 && piece.sourceScaleY == 2)
        #expect(try pixel(result.image, x: 0, y: 0) == [255, 0, 0, 255])
        let tail = try pixel(result.image, x: 2, y: 0)
        #expect(tail[3] < 255)
    }
    @Test func knownByteCornersKeepTopLeftOrientationUnderTheWindowContentMapping() throws {
        let bytes = Data([UInt8](arrayLiteral: 255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 0, 255))
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let input = try #require(CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: .init(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let window = CoreCaptureWindow(id: 99, processID: 123, bounds: CGRect(x: 5, y: 6, width: 100, height: 100), generation: UUID())
        let output = try CoreCaptureCompositor().compose(windowContent: .init(window: window,
            contentRect: CGRect(x: 17, y: 23, width: 1, height: 1), nativeScale: 2, image: input),
            limits: .init(maximumPixels: 100, maximumDimension: 10)).image
        try diagnose("window-byte-corners", input: input, output: output)
        for y in 0..<2 {
            for x in 0..<2 {
                let actual = try pixel(output, x: x, y: y), expected = try pixel(input, x: x, y: y)
                #expect(actual == expected)
            }
        }
    }
    private func diagnose(_ name: String, input: CGImage, output: CGImage) throws {
        let facts: [String: Any] = ["inputSpace": String(describing: input.colorSpace), "outputSpace": String(describing: output.colorSpace),
            "inputFirst": try pixel(input, x: 0, y: 0), "outputFirst": try pixel(output, x: 0, y: 0),
            "inputLast": try pixel(input, x: input.width - 1, y: input.height - 1),
            "outputLast": try pixel(output, x: output.width - 1, y: output.height - 1),
            "inputBitmap": input.bitmapInfo.rawValue, "outputBitmap": output.bitmapInfo.rawValue]
        Attachment.record(try JSONSerialization.data(withJSONObject: facts, options: [.sortedKeys]), named: name + ".json")
        for (label, image) in [("input", input), ("output", output)] {
            let data = try #require(CFDataCreateMutable(nil, 0))
            let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil); try #require(CGImageDestinationFinalize(destination))
            Attachment.record(data as Data, named: name + "-" + label + ".png")
        }
    }
    private func image(width: Int, height: Int) throws -> CGImage {
        // 确定字节而非CGColor到设备profile的转换，才可逐分量断言原色。
        let pixels = Array(repeating: [UInt8](arrayLiteral: 255, 0, 0, 255), count: width * height).flatMap { $0 }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: .init(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let bytes = try #require(image.dataProvider?.data)
        let data = bytes as Data, offset = y * image.bytesPerRow + x * 4
        return Array(data[offset..<(offset + 4)])
    }
}
