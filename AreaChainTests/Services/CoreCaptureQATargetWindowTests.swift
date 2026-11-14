import AppKit
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreCaptureQATargetWindowTests {
    @Test func candidateConstructsAHiddenOpaqueSelfDrawnCanvasWithoutPlatformRegistration() throws {
        let owner = CoreCaptureQATargetWindow(registry: WindowRegistry())
        let window = try owner.construct(); defer { window.close() }
        #expect(!window.isVisible && window.isOpaque && window.alphaValue == 1 && !window.hasShadow)
        #expect(window.animationBehavior == .none)
        let canvas = try #require(window.contentView as? CoreCaptureQACanvas)
        #expect(canvas.isOpaque && canvas.bounds.size == NSSize(width: 640, height: 360) && canvas.subviews.isEmpty)
        let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
        let width = bitmap.pixelsWide, height = bitmap.pixelsHigh
        let rawRed = try #require(bitmap.colorAt(x: width / 64, y: height / 36))
        let rawBlue = try #require(bitmap.colorAt(x: width - width / 64, y: height - height / 36))
        let rawWhite = try #require(bitmap.colorAt(x: width / 2, y: height / 12))
        // colorAt返回的NSColor仍标作generic RGB；分量须按bitmap实际已核的sRGB profile解释，不能再做generic→sRGB转换。
        try #require(bitmap.colorSpace == NSColorSpace.sRGB)
        let red = rawRed, blue = rawBlue, white = rawWhite
        let sample: [String: String] = ["bitmapColorSpace": String(describing: bitmap.colorSpace),
            "redPoint": "\(width / 64),\(height / 36)", "redRaw": String(describing: rawRed), "redInBitmapSRGB": String(describing: red),
            "bluePoint": "\(width - width / 64),\(height - height / 36)", "blueRaw": String(describing: rawBlue), "blueInBitmapSRGB": String(describing: blue),
            "whiteRaw": String(describing: rawWhite), "whiteInBitmapSRGB": String(describing: white), "pixels": "\(width)x\(height)"]
        Attachment.record(try JSONSerialization.data(withJSONObject: sample, options: [.sortedKeys]), named: "candidate-pixel-values.json")
        Attachment.record(try #require(bitmap.representation(using: .png, properties: [:])), named: "candidate-self-view.png")
        #expect(red.redComponent > 0.9 && red.greenComponent < 0.1 && red.blueComponent < 0.1)
        #expect(blue.blueComponent > 0.9 && blue.redComponent < 0.1 && blue.greenComponent < 0.1)
        #expect(white.redComponent > 0.9 && white.greenComponent > 0.9 && white.blueComponent > 0.9 && white.alphaComponent == 1)
    }
}
