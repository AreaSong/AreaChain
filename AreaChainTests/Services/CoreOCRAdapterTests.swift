import AppKit
import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreOCRAdapterTests {
    @Test func actualVisionCapabilitiesIncludeRequestedChineseAndEnglishWithoutFallback() throws {
        let config = CoreOCRVisionConfiguration()
        let capabilities = try CoreOCRVisionRecognizer().capabilities(config)
        #expect(capabilities.engine == "com.apple.Vision.VNRecognizeTextRequest" && capabilities.revision == 3)
        #expect(config.languages.allSatisfy { capabilities.supportedLanguages.contains($0) })
        var unsupported = config; unsupported.languages = ["not-a-real-language"]
        #expect(throws: CoreOCRVisionError.unsupportedLanguage("not-a-real-language")) {
            try CoreOCRVisionRecognizer().recognize(CoreOCRAdapterFixture.image(["owned text"]), configuration: unsupported)
        }
    }

    @Test(arguments: [["资源识别测试", "中文文字"], ["SYNTHETIC RESOURCE", "English recognition"], ["资源测试 English", "中文 mixed text"]])
    func actualVisionRecognizesSelfGeneratedChineseEnglishAndMixedImages(lines: [String]) async throws {
        let image = try CoreOCRAdapterFixture.image(lines)
        let result = try await Task.detached { try CoreOCRVisionRecognizer().recognize(image) }.value
        #expect(!result.lines.isEmpty)
        for original in lines {
            let expected = original.filter { !$0.isWhitespace }.lowercased()
            let actual = result.text.filter { !$0.isWhitespace }.lowercased()
            #expect(actual.contains(expected))
        }
        #expect(result.lines.enumerated().allSatisfy { $0.offset == $0.element.observationIndex })
        #expect(result.lines.allSatisfy { (0...1).contains($0.confidence) && $0.bounds.minX >= 0 && $0.bounds.maxX <= 1 &&
            $0.bounds.minY >= 0 && $0.bounds.maxY <= 1 && $0.bounds.width > 0 && $0.bounds.height > 0 })
        Attachment.record(try JSONEncoder().encode(CoreOCRAdapterEvidence(result, pixels: [image.width, image.height])),
            named: "vision-actual-result.json")
    }

    @Test func blankImageReturnsActualEmptyObservationsAndCancellationNeverReturnsEmptySuccess() async throws {
        let image = try CoreOCRAdapterFixture.image([])
        let result = try await Task.detached { try CoreOCRVisionRecognizer().recognize(image) }.value
        #expect(result.lines.isEmpty && result.text.isEmpty)
        let cancelled = CoreOCRCancellation(); cancelled.cancel()
        #expect(throws: CancellationError.self) { try CoreOCRVisionRecognizer().recognize(image, cancellation: cancelled) }
    }

    @Test func imageRasterUsesFullResolutionAndRecordsFixedSourceWithoutPreviewDownscaling() throws {
        let image = try CoreOCRAdapterFixture.image(["FULL RESOLUTION"], width: 2400, height: 900)
        let bytes = try CoreOCRAdapterFixture.png(image)
        let input = try CoreOCRAdapterFixture.content(bytes, mediaType: "image/png")
        let source = CoreOCRAdapterBytes(bytes)
        let page = try CoreOCRRasterizer().page(content: input, source: source, number: 1)
        #expect(page.source == input.reference && page.image.width == 2400 && page.image.height == 900)
        #expect(page.page == 1 && page.pageCount == 1 && page.originalOrientation == 1 && page.pdfDPI == nil)
        #expect(source.maximumRequested <= 1024 * 1024)
    }

    @Test func PDFPagesRasterAtExplicitOCRDPIAndRunActualImageRecognition() async throws {
        let pdf = try CoreOCRAdapterFixture.pdf([["FIRST OWN PAGE", "资源第一页"], ["SECOND OWN PAGE", "资源第二页"]])
        let input = try CoreOCRAdapterFixture.content(pdf, mediaType: "application/pdf")
        let source = CoreOCRAdapterBytes(pdf)
        var observed: [String] = []
        for number in 1...2 {
            let page = try CoreOCRRasterizer().page(content: input, source: source, number: number)
            #expect(page.source == input.reference && page.page == number && page.pageCount == 2 && page.pdfDPI == 300)
            #expect(page.image.width == 2500 && page.image.height == 3334)
            let result = try await Task.detached { try CoreOCRVisionRecognizer().recognize(page.image) }.value
            try page.validateSource()
            observed.append(result.text)
            #expect(result.text.contains(number == 1 ? "FIRST OWN PAGE" : "SECOND OWN PAGE"))
            #expect(result.text.filter { !$0.isWhitespace }.contains(number == 1 ? "资源第一页" : "资源第二页"))
        }
        #expect(observed.count == 2 && observed[0] != observed[1] && source.maximumRequested <= 1024 * 1024)
        #expect(throws: CoreOCRRasterError.missingPage) { try CoreOCRRasterizer().page(content: input, source: source, number: 3) }
    }

    @Test func corruptAndPixelBudgetFailuresAreNotNoTextAndDoNotFallBackToAnotherPage() throws {
        let bytes = Data("broken pdf page".utf8), content = try CoreOCRAdapterFixture.content(bytes, mediaType: "application/pdf")
        #expect(throws: CoreOCRRasterError.corrupt) {
            try CoreOCRRasterizer().page(content: content, source: CoreOCRAdapterBytes(bytes), number: 1)
        }
        let image = try CoreOCRAdapterFixture.png(CoreOCRAdapterFixture.image(["owned pixels"]))
        let imageContent = try CoreOCRAdapterFixture.content(image, mediaType: "image/png")
        #expect(throws: CoreOCRRasterError.pixelBudget) {
            try CoreOCRRasterizer().page(content: imageContent, source: CoreOCRAdapterBytes(image), number: 1,
                budget: .init(pdfDPI: 300, maximumPixels: 100, maximumDimension: 12000))
        }
    }
    @Test func largerThanInlineTIFFUsesTheActualManagedBoundedReaderForRecognition() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let image = try CoreOCRAdapterFixture.image(["LARGE FIXED RESOURCE"], width: 4096, height: 4096)
        let bytes = try CoreOCRAdapterFixture.tiff(image)
        #expect(bytes.count > ResourceStageInput.maximumInlineByteCount)
        let source = try await fixture.importFile(try fixture.file("large-owned.tiff", bytes), name: "Large owned image")
        let opened = try fixture.task.store.openResource(.fixed(source.content.reference))
        #expect(opened.bytes == nil)
        let input = try OCRInputPage(source: source.content.reference)
        let config = try CoreOCRAction.configuration()
        let runner = CoreOCRPageRecognizer(resources: fixture.task.store)
        let result = try await Task.detached {
            try runner.recognize(input, configuration: config, attempt: UUID(), cancellation: .init())
        }.value
        #expect(result.state == .recognized && result.text.contains("LARGE FIXED RESOURCE"))
        #expect(result.rasterSize?.width == 4096 && result.rasterSize?.height == 4096)
        let evidence: [String: Any] = ["encodedBytes": bytes.count, "storedBytes": source.content.byteCount,
            "digest": source.content.digest, "inlineBytesWereNil": opened.bytes == nil,
            "library": input.source.object.library.rawValue.uuidString, "object": input.source.object.object.rawValue.uuidString,
            "contentRevision": input.source.contentRevision.rawValue.uuidString, "page": input.page,
            "width": result.rasterSize?.width ?? 0, "height": result.rasterSize?.height ?? 0,
            "engine": config.engineIdentifier, "engineRevision": config.engineRevision, "languages": config.languages,
            "configuredPDFDPI": config.raster.pdfDPI, "maximumPixels": config.raster.maximumPixelCount,
            "minimumTextHeight": config.vision.minimumTextHeight, "languageCorrection": config.vision.languageCorrection,
            "automaticLanguageDetection": config.vision.automaticLanguageDetection,
            "coordinateSpace": "normalized lower-left; engineSequence is not guaranteed reading order", "text": result.text]
        let data = try JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys, .prettyPrinted])
        Attachment.record(data, named: "actual-large-managed-tiff-ocr.json")
    }

    @Test func sameLengthOtherBytesCannotBeLabelledAsTheRequestedFixedVersion() throws {
        var original = try CoreOCRAdapterFixture.png(CoreOCRAdapterFixture.image(["FIXED A"]))
        var replacement = try CoreOCRAdapterFixture.png(CoreOCRAdapterFixture.image(["FIXED B"]))
        let count = max(original.count, replacement.count)
        original.append(Data(count: count - original.count)); replacement.append(Data(count: count - replacement.count))
        #expect(CGImageSourceCreateWithData(original as CFData, nil) != nil)
        #expect(CGImageSourceCreateWithData(replacement as CFData, nil) != nil)
        let content = try CoreOCRAdapterFixture.content(original, mediaType: "image/png")
        #expect(throws: CoreOCRRasterError.invalidSource) {
            try CoreOCRRasterizer().page(content: content, source: CoreOCRAdapterBytes(replacement), number: 1)
        }
    }

    @Test func extremePDFRasterDimensionsFailAsBudgetInsteadOfIntegerTrap() throws {
        let bytes = try CoreOCRAdapterFixture.pdf([["owned page"]], width: 72, height: 72)
        let content = try CoreOCRAdapterFixture.content(bytes, mediaType: "application/pdf")
        #expect(throws: CoreOCRRasterError.pixelBudget) {
            try CoreOCRRasterizer().page(content: content, source: CoreOCRAdapterBytes(bytes), number: 1,
                budget: .init(pdfDPI: Double(Int.max), maximumPixels: Int.max, maximumDimension: Int.max))
        }
    }

    @Test func pageRecognizerReadsActualManagedFixedBytesAfterCurrentAndOriginalPathChange() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let original = try fixture.file("ocr-fixed.png", CoreOCRAdapterFixture.png(CoreOCRAdapterFixture.image(["FIXED MANAGED SOURCE"])))
        let saved = try await fixture.importFile(original, name: "OCR source")
        let replacement = try fixture.file("current-text.txt", Data("current is a text file".utf8))
        #expect(!fixture.command("/resource update \"OCR source\" --source \"\(replacement.path)\""))
        await fixture.workspace.resourceWork?.value
        try Data("original source path changed".utf8).write(to: original)
        let input = try OCRInputPage(source: saved.content.reference)
        let configuration = try OCRConfiguration(engineIdentifier: "com.apple.Vision.VNRecognizeTextRequest", engineRevision: 3,
            languages: ["zh-Hans", "en-US"])
        let recognizer = CoreOCRPageRecognizer(resources: fixture.task.store), attempt = UUID()
        let result = try await Task.detached {
            try recognizer.recognize(input, configuration: configuration, attempt: attempt, cancellation: .init())
        }.value
        #expect(result.input == input && result.attempt == attempt && result.configuration == configuration)
        #expect(result.state == .recognized && result.text.contains("FIXED MANAGED SOURCE"))
        #expect(result.rasterSize?.width == 1600 && result.rasterSize?.height == 800 && result.sourceOrientation == .up)
        #expect(result.observations.allSatisfy { $0.readingOrder == nil && $0.bounds != nil && $0.confidence != nil })
        #expect(try fixture.resources.readTarget(.name("OCR source")).content.reference != input.source)
    }

}

@MainActor enum CoreOCRAdapterFixture {
    static func image(_ lines: [String], width: Int = 1600, height: Int = 800) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, text) in lines.enumerated() {
            (text as NSString).draw(at: NSPoint(x: 70, y: height - 160 - index * 140),
                withAttributes: [.font: NSFont.systemFont(ofSize: 72), .foregroundColor: NSColor.black])
        }
        return try #require(context.makeImage())
    }
    static func png(_ image: CGImage) throws -> Data {
        let data = try #require(CFDataCreateMutable(nil, 0))
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil); try #require(CGImageDestinationFinalize(destination)); return data as Data
    }
    static func tiff(_ image: CGImage) throws -> Data {
        let data = try #require(CFDataCreateMutable(nil, 0))
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination)); return data as Data
    }
    static func pdf(_ pages: [[String]], width: CGFloat = 600, height: CGFloat = 800) throws -> Data {
        let data = try #require(CFDataCreateMutable(nil, 0)), consumer = try #require(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: width, height: height)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for lines in pages {
            context.beginPDFPage(nil)
            let image = try image(lines)
            context.draw(image, in: CGRect(x: 0, y: 300, width: 600, height: 300))
            context.endPDFPage()
        }
        context.closePDF(); return data as Data
    }
    static func content(_ bytes: Data, mediaType: String) throws -> ResourceContentVersion {
        try .init(reference: .init(object: .init(library: .fresh(), object: .fresh()), contentRevision: .fresh()), filename: "own",
            mediaType: mediaType, byteCount: bytes.count, digest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
    }
}

private final class CoreOCRAdapterBytes: ResourceByteSource, @unchecked Sendable {
    let bytes: Data
    var byteCount: Int { bytes.count }
    private let lock = NSLock()
    private var requested = 0
    var maximumRequested: Int { lock.lock(); defer { lock.unlock() }; return requested }
    init(_ bytes: Data) { self.bytes = bytes }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        lock.lock(); requested = max(requested, maximumByteCount); lock.unlock()
        guard offset >= 0, offset <= bytes.count, maximumByteCount > 0 else { throw CoreOCRRasterError.invalidSource }
        return bytes.subdata(in: offset..<min(bytes.count, offset + maximumByteCount))
    }
}

private struct CoreOCRAdapterEvidence: Encodable {
        let engine: String, revision: Int, languages: [String], supportedLanguages: [String], pixels: [Int]
        let coordinateSpace = "normalized lower-left; Vision observation sequence, not a guaranteed reading order"
        let lines: [CoreOCRAdapterLineEvidence]
        init(_ value: CoreOCRVisionOutput, pixels: [Int]) {
            engine = value.capabilities.engine; revision = value.capabilities.revision
            languages = value.configuration.languages; supportedLanguages = value.capabilities.supportedLanguages; self.pixels = pixels
            lines = value.lines.map { .init(text: $0.text, confidence: $0.confidence, index: $0.observationIndex,
                box: [$0.bounds.minX, $0.bounds.minY, $0.bounds.width, $0.bounds.height]) }
        }
    }

private struct CoreOCRAdapterLineEvidence: Encodable {
    let text: String
    let confidence: Float
    let index: Int
    let box: [Double]
}
