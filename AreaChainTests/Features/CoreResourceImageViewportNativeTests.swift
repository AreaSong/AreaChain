import AppKit
import ApplicationCore
import CoreGraphics
import Domain
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreResourceImageViewportRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func oneViewportRendersTheRealFixedImageAndClockwiseViewingInBothWindowSizes(language: String, scheme: ColorScheme) async throws {
        let data = try await CoreResourceImageViewportData(); defer { data.close() }
        for minimum in [false, true] {
            let host = try CoreTaskNativeHost(data: data.fixture.task, language: language, scheme: scheme,
                size: minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize,
                workspace: data.fixture.workspace)
            defer { host.close() }
            host.window.colorSpace = .sRGB
            try await SystemPageHost.settle(host.window)
            let canvas = try #require(SettingsButtonTestSupport.elements(host.window.contentView).compactMap { $0 as? CoreResourceImageCanvasView }.first)
            try await SettingsButtonTestSupport.reveal(canvas, in: host.window)
            try await SystemPageHost.settle(host.window)
            let panel = try host.strings(identifier: "image.viewer.panel")
            #expect(panel.contains(L10n.string("image.viewer.fit", locale: host.locale)))
            #expect(panel.contains(L10n.string("image.viewer.actual", locale: host.locale)))
            #expect(canvas.bounds.height == DaybookMetrics.ImageViewer.viewportHeight && canvas.visibleRect.height > 0)
            #expect(data.fixture.workspace.invokeImageView(.fit))
            try await SystemPageHost.settle(host.window)
            try Self.assertCorners(canvas, expected: [.red, .green, .blue, .yellow])
            #expect(data.fixture.workspace.invokeImageView(.rotate))
            try await SystemPageHost.settle(host.window)
            try Self.assertCorners(canvas, expected: [.blue, .red, .yellow, .green])
            #expect(data.fixture.workspace.invokeImageView(.actual))
            try await SystemPageHost.settle(host.window)
            let geometry = try #require(canvas.geometry)
            #expect(geometry.scale * host.window.backingScaleFactor == 1)
            #expect(geometry.displayedSize == CGSize(width: 200 / host.window.backingScaleFactor, height: 400 / host.window.backingScaleFactor))
            if language == "en", scheme == .light, !minimum { try host.attachPNG("resource-viewer-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("resource-viewer-zh-dark-minimum") }
            for _ in 0..<3 { #expect(data.fixture.workspace.invokeImageView(.rotate)) }
            #expect(data.fixture.workspace.imageViewer.geometry?.quarterTurns == 0)
            let fixed = try data.fixture.task.store.readResource(data.source.metadata.reference.object)
            #expect(fixed == data.source)
        }
    }
    fileprivate static func assertCorners(_ canvas: CoreResourceImageCanvasView, expected: [ViewportColor]) throws {
        canvas.displayIfNeeded()
        let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
        try #require(bitmap.colorSpace == .sRGB, "Controlled host must provide an actual sRGB cache: \(bitmap.colorSpace)")
        let geometry = try #require(canvas.geometry), frame = geometry.imageFrame
        let input = try #require(canvas.image), inputBytes = try #require(input.dataProvider?.data) as Data
        var readings: [[String: Any]] = []
        let locations = [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)]
        for (offset, location) in locations.enumerated() {
            let point = CGPoint(x: frame.minX + frame.width * location.0, y: frame.minY + frame.height * location.1)
            let x = Int(point.x / canvas.bounds.width * CGFloat(bitmap.pixelsWide))
            let y = Int(point.y / canvas.bounds.height * CGFloat(bitmap.pixelsHigh))
            let rawColor = try #require(bitmap.colorAt(x: x, y: y))
            let color = try #require(rawColor.usingColorSpace(.sRGB))
            let genericInterpretation = [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
            let components = [rawColor.redComponent, rawColor.greenComponent, rawColor.blueComponent, rawColor.alphaComponent]
            let embeddedSpace = try #require(bitmap.colorSpace.cgColorSpace)
            let embeddedCGColor = try #require(CGColor(colorSpace: embeddedSpace, components: components))
            let explicitColor = try #require(NSColor(cgColor: embeddedCGColor)?.usingColorSpace(.sRGB))
            let actual = [explicitColor.redComponent, explicitColor.greenComponent, explicitColor.blueComponent]
                .map { Int(($0 * 255).rounded()) }
            let inputPoint = expected[offset].inputPoint(width: input.width, height: input.height)
            let inputOffset = inputPoint.y * input.bytesPerRow + inputPoint.x * 4
            let outputOffset = y * bitmap.bytesPerRow + x * bitmap.samplesPerPixel
            let outputBytes = try #require(bitmap.bitmapData)
            readings.append(["location": [x, y], "inputLocation": [inputPoint.x, inputPoint.y],
                "inputRGBA": Array(inputBytes[inputOffset..<(inputOffset + 4)]),
                "inputProfile": String(describing: input.colorSpace), "inputBitmapInfo": input.bitmapInfo.rawValue,
                "outputRaw": Array(UnsafeBufferPointer(start: outputBytes + outputOffset, count: bitmap.samplesPerPixel)),
                "bitmapProfile": bitmap.colorSpace.description, "bitmapInfo": bitmap.bitmapFormat.rawValue,
                "colorAtSpace": rawColor.colorSpace.description, "colorAtComponents": components.map(Double.init),
                "usingSRGB": genericInterpretation, "explicitEmbeddedProfileSRGB": actual, "expected": expected[offset].rgb])
            #expect(actual == expected[offset].rgb, "Pixel \(offset), profile \(bitmap.colorSpace), at \(x),\(y): \(actual)")
            #expect(rawColor.alphaComponent == 1 && inputBytes[inputOffset + 3] == 255)
        }
        Attachment.record(try JSONSerialization.data(withJSONObject: readings, options: [.prettyPrinted, .sortedKeys]),
            named: "viewer-same-input-output-profile.json")
    }
}

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreResourceImageViewportOrientationTests {
    @Test(arguments: Array(UInt32(1)...UInt32(8)))
    func originalEXIFIsProjectedInTheViewportWithoutRewritingTheFullImage(orientation: UInt32) async throws {
        let data = try await CoreResourceImageViewportData(orientation: orientation); defer { data.close() }
        let host = try CoreTaskNativeHost(data: data.fixture.task, language: "en", workspace: data.fixture.workspace)
        defer { host.close() }; host.window.colorSpace = .sRGB
        try await SystemPageHost.settle(host.window)
        let canvas = try #require(SettingsButtonTestSupport.elements(host.window.contentView).compactMap { $0 as? CoreResourceImageCanvasView }.first)
        try await SettingsButtonTestSupport.reveal(canvas, in: host.window)
        #expect(data.fixture.workspace.invokeImageView(.fit)); try await SystemPageHost.settle(host.window)
        let expected: [[ViewportColor]] = [
            [.red, .green, .blue, .yellow], [.green, .red, .yellow, .blue],
            [.yellow, .blue, .green, .red], [.blue, .yellow, .red, .green],
            [.red, .blue, .green, .yellow], [.blue, .red, .yellow, .green],
            [.yellow, .green, .blue, .red], [.green, .yellow, .red, .blue]
        ]
        let corners = expected[Int(orientation) - 1]
        try CoreResourceImageViewportRenderingTests.assertCorners(canvas, expected: corners)
        let viewer = data.fixture.workspace.imageViewer
        #expect(viewer.imageOrientation == orientation && viewer.image?.width == 400 && viewer.image?.height == 200)
        #expect(viewer.geometry?.pixelSize.width == (orientation >= 5 ? 200 : 400))
        #expect(data.fixture.workspace.invokeImageView(.rotate)); try await SystemPageHost.settle(host.window)
        try CoreResourceImageViewportRenderingTests.assertCorners(canvas, expected: [corners[2], corners[0], corners[3], corners[1]])
        let unchanged = try data.fixture.task.store.readResource(data.source.metadata.reference.object)
        #expect(unchanged == data.source)
    }
}

@Suite(.serialized) @MainActor
struct CoreResourceImageViewportInputTests {
    @Test func viewerKeysStayInTheFocusedCanvasAndDoNotStealAnUnsubmittedHeaderCommand() async throws {
        let data = try await CoreResourceImageViewportData(); defer { data.close() }
        let f = data.fixture, viewer = f.workspace.imageViewer
        f.task.session.commandDraft = "/viewer zoom "
        let host = try CoreTaskNativeHost(data: f.task, workspace: f.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window); try await SystemPageHost.settle(host.window)
        let canvas = try #require(SettingsButtonTestSupport.elements(host.window.contentView).compactMap { $0 as? CoreResourceImageCanvasView }.first)
        let field = try #require(host.fields.first)
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setSelectedRange(.init(location: editor.string.utf16.count, length: 0))
        editor.setMarkedText("组合", selectedRange: .init(location: 2, length: 0), replacementRange: .init(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText() && viewer.geometry?.quarterTurns == 0)
        editor.unmarkText()
        editor.insertText("r", replacementRange: .init(location: editor.string.utf16.count, length: 0))
        try await SystemPageHost.settle(host.window)
        let text = f.task.session.commandDraft
        #expect(viewer.geometry?.quarterTurns == 0 && text.hasSuffix("r"))
        try await SettingsButtonTestSupport.reveal(canvas, in: host.window)
        try #require(host.window.makeFirstResponder(canvas))
        host.window.sendEvent(try key("r", code: 15, host: host))
        try await SystemPageHost.settle(host.window)
        #expect(viewer.geometry?.quarterTurns == 1 && f.task.session.commandDraft == text)
        host.window.sendEvent(try key("1", code: 18, host: host))
        try await SystemPageHost.settle(host.window)
        #expect(viewer.geometry?.backingPixelsPerImagePixel == 1)
        host.window.sendEvent(try key("+", code: 24, host: host))
        try await SystemPageHost.settle(host.window)
        #expect(viewer.geometry?.backingPixelsPerImagePixel == 2 && f.task.session.commandDraft == text)
        host.window.sendEvent(try key("f", code: 3, host: host))
        try await SystemPageHost.settle(host.window)
        #expect(viewer.geometry?.mode == .fit && host.window.firstResponder === canvas)
        let fixed = try f.task.store.readResource(data.source.metadata.reference.object)
        #expect(fixed == data.source)
    }
    private func key(_ character: String, code: UInt16, host: CoreTaskNativeHost) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.window.windowNumber,
            context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
    }
}

private enum ViewportColor {
    case red, green, blue, yellow
    var rgb: [Int] {
        switch self {
        case .red: [255, 0, 0]
        case .green: [0, 255, 0]
        case .blue: [0, 0, 255]
        case .yellow: [255, 255, 0]
        }
    }
    func inputPoint(width: Int, height: Int) -> (x: Int, y: Int) {
        switch self {
        case .red: (width / 4, height / 4)
        case .green: (width * 3 / 4, height / 4)
        case .blue: (width / 4, height * 3 / 4)
        case .yellow: (width * 3 / 4, height * 3 / 4)
        }
    }
}

@MainActor private final class CoreResourceImageViewportData {
    let fixture: CoreResourceWorkspaceFixture
    let source: ResourceSnapshot
    init(orientation: UInt32 = 1) async throws {
        fixture = try CoreResourceWorkspaceFixture()
        let width = 400, height = 200
        var raw = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let color: ViewportColor = y < height / 2 ? (x < width / 2 ? .red : .green) : (x < width / 2 ? .blue : .yellow)
                for (component, value) in color.rgb.enumerated() { raw[(y * width + x) * 4 + component] = UInt8(value) }
            }
        }
        let provider = try #require(CGDataProvider(data: Data(raw) as CFData))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: space, bitmapInfo: .init(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let bytes = try #require(CFDataCreateMutable(nil, 0))
        let type = orientation == 1 ? UTType.png : UTType.tiff
        let destination = try #require(CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        source = try await fixture.importFile(fixture.file(orientation == 1 ? "viewer.png" : "viewer.tiff", bytes as Data), name: "Viewer / 看图")
        _ = fixture.workspace.invokeResource(.open, input: .init(reference: .fixed(source.content.reference)))
        await fixture.workspace.resourcePreviewWork?.value; await fixture.workspace.imageViewer.work?.value
    }
    func close() { fixture.close() }
}
