import ApplicationCore
import CoreContracts
import CoreGraphics
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCapturedResourceBridgeTests {
    @Test func oneSyntheticCaptureBecomesARealPNGJournalThenFixedPreviewAndActualOCRAfterReopen() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let image = try CoreOCRAdapterFixture.image(["CAPTURE PIPELINE"])
        let display = CoreCaptureSurface(id: 40, bounds: CGRect(x: -800, y: -400, width: 1600, height: 800),
            pixelWidth: image.width, pixelHeight: image.height, generation: UUID())
        let piece = CoreCapturePixelPiece(nativeID: display.id, isWindow: false, coordinateSpace: .sourcePixelsTopLeft,
            sourceRect: CGRect(x: 0, y: 0, width: 1600, height: 800), outputRect: CGRect(x: 0, y: 0, width: 1600, height: 800),
            transform: .identity, sourceScaleX: 1, sourceScaleY: 1)
        let provider = CoreSyntheticCaptureProvider(displays: [display], windows: []) { _ in
            [.init(id: UUID(), image: image, capturedAt: Date(), outputPixelsPerPoint: 1, pieces: [piece])]
        }
        let capture = CoreCaptureSession(provider: provider, limits: .init(maximumPixels: 2_000_000, maximumDimension: 2000))
        try capture.capture(target: .display(display), policy: .init()); await capture.work?.value
        let batch = try #require(capture.current)
        let bridge = CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library)
        let prepared = try await bridge.prepare(batch, name: "Captured source")
        let journal = try #require(prepared.first)
        let beforePublication = try fixture.task.store.listResources(limit: 100, after: nil)
        #expect(prepared.count == 1 && journal.publication == nil && beforePublication.items.isEmpty)
        guard case .create(let original) = journal.request.mutation else { Issue.record("not a captured resource request"); return }
        #expect(original.content.mediaType == "image/png" && original.content.capture?.pixelWidth == 1600)
        #expect(original.content.capture?.pixelHeight == 800 && original.content.capture?.pieces.first?.source.nativeID == 40)
        try fixture.task.store.close()
        let reopened = try TemporaryTaskStore(temporaryRoot: fixture.task.root, scope: .init(library: fixture.task.library))
        defer { try? reopened.close() }
        let restored = CoreCapturedResourceBridge(port: reopened, library: fixture.task.library)
        let discovered = try await restored.reload()
        #expect(discovered.count == 1 && discovered[0].request == journal.request)
        let result = try await restored.publish(journal.reference)
        let saved = try #require(result)
        #expect(saved == original)
        let read = try reopened.openResource(.fixed(saved.content.reference))
        let visual = try CoreResourcePreviewDecoder().decode(read)
        guard case .image(let pixels) = visual else { Issue.record("journal bytes were not a real PNG"); return }
        #expect(pixels.width == 1600 && pixels.height == 800)
        let input = try OCRInputPage(source: saved.content.reference)
        let configuration = try CoreOCRAction.configuration()
        let recognizer = CoreOCRPageRecognizer(resources: reopened)
        let recognized = try await Task.detached {
            try recognizer.recognize(input, configuration: configuration, attempt: UUID(), cancellation: .init())
        }.value
        #expect(recognized.state == .recognized && recognized.text.contains("CAPTURE PIPELINE"))
        let again = try await restored.publish(journal.reference)
        let resources = try reopened.listResources(limit: 100, after: nil)
        let count = await provider.captureCount
        #expect(again == saved && resources.items.count == 1 && count == 1)
    }

    @Test func publicationReplyLossRecoversTheOriginalDurablePNGWithoutRecapture() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let image = try CoreOCRAdapterFixture.image(["ORIGINAL CAPTURE BYTES"])
        let display = CoreCaptureSurface(id: 7, bounds: CGRect(x: 0, y: 0, width: 1600, height: 800),
            pixelWidth: 1600, pixelHeight: 800, generation: UUID())
        let piece = CoreCapturePixelPiece(nativeID: 7, isWindow: false, coordinateSpace: .sourcePixelsTopLeft,
            sourceRect: display.bounds, outputRect: display.bounds, transform: .identity, sourceScaleX: 1, sourceScaleY: 1)
        let provider = CoreSyntheticCaptureProvider(displays: [display], windows: []) { _ in
            [.init(id: UUID(), image: image, capturedAt: Date(), outputPixelsPerPoint: 1, pieces: [piece])]
        }
        let capture = CoreCaptureSession(provider: provider, limits: .init(maximumPixels: 2_000_000, maximumDimension: 2000))
        try capture.capture(target: .display(display), policy: .init()); await capture.work?.value
        let batch = try #require(capture.current)
        let fault = CapturePublishReplyFault(fixture.task.store)
        let bridge = CoreCapturedResourceBridge(port: fault, library: fixture.task.library)
        let prepared = try await bridge.prepare(batch, name: "Original capture")
        let original = try #require(prepared.first)
        do { _ = try await bridge.publish(original.reference); Issue.record("expected a lost reply") }
        catch CoreCaptureError.uncertainPublication { }
        let restored = CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library)
        let journals = try await restored.reload()
        #expect(journals.first?.request == original.request)
        let resolved = try await restored.publish(original.reference)
        let resources = try fixture.task.store.listResources(limit: 100, after: nil)
        let count = await provider.captureCount
        #expect(resolved != nil && resources.items.count == 1 && count == 1 && fault.publications == 1)
    }
}

private final class CapturePublishReplyFault: CapturedImportPort, @unchecked Sendable {
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var count = 0
    var publications: Int { lock.lock(); defer { lock.unlock() }; return count }
    init(_ store: TemporaryTaskStore) { self.store = store }
    func prepareCapturedImport(_ input: CapturedImportInput, bytes: any ResourceByteSource) throws -> CapturedImportPreparation {
        try store.prepareCapturedImport(input, bytes: bytes)
    }
    func readCapturedImport(_ reference: CommitRequestRef) throws -> CapturedImportSnapshot? { try store.readCapturedImport(reference) }
    func listCapturedImports(limit: Int, after: CommitRequestRef?) throws -> CapturedImportPage { try store.listCapturedImports(limit: limit, after: after) }
    func openCapturedImport(_ reference: CommitRequestRef) throws -> ResourceVersionRead { try store.openCapturedImport(reference) }
    func publishCapturedImport(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot> {
        lock.lock(); count += 1; lock.unlock()
        _ = try store.publishCapturedImport(reference)
        throw CoreCaptureError.uncertainPublication
    }
    func resolveCapturedImport(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? {
        try store.resolveCapturedImport(reference)
    }
}
