import ApplicationCore
import CoreContracts
import CoreGraphics
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCapturePreparationTests {
    @Test(arguments: [false, true])
    func knownRejectedOrInvalidProvenanceCanBeDiscardedWithoutLosingPixelsBeforeTheExplicitDiscard(invalid: Bool) async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let rig = try CapturePreparationRig(fixture, mode: .rejected, invalid: invalid)
        try rig.capture.capture(rig.scene.targets[0]); await rig.capture.work?.value
        let batch = try #require(rig.capture.session.current)
        try rig.capture.save(batch.request.id, name: "Original"); await rig.capture.work?.value
        #expect(rig.capture.messageKey == "capture.failed" && rig.capture.canDiscard(batch.request.id))
        #expect(rig.capture.session.current?.frames[0].id == batch.frames[0].id)
        try rig.capture.discard(batch.request.id)
        let resources = try fixture.task.store.listResources(limit: 10, after: nil)
        #expect(rig.capture.prepareToClose() && resources.items.isEmpty)
    }

    @Test(arguments: [false, true])
    func unknownPreparationRetainsTheOriginalRequestAndSavedJournalRecoveryUnlocksClose(durable: Bool) async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let rig = try CapturePreparationRig(fixture, mode: durable ? .unknownAfter : .unknownBefore)
        try rig.capture.capture(rig.scene.targets[0]); await rig.capture.work?.value
        let batch = try #require(rig.capture.session.current)
        try rig.capture.save(batch.request.id, name: "Frozen original"); await rig.capture.work?.value
        #expect(rig.capture.messageKey == "capture.uncertain" && !rig.capture.canDiscard(batch.request.id) && !rig.capture.prepareToClose())
        let firstRequest = try #require(rig.fault.firstInput)
        rig.capture.name = "Later name"; rig.fault.set(.pass)
        if durable {
            try rig.capture.reload(); await rig.capture.work?.value
            let journal = try #require(rig.capture.journals.first)
            #expect(journal.reference == firstRequest.reference)
            try rig.capture.recover(journal.reference, retry: true); await rig.capture.work?.value
        } else {
            try rig.capture.save(batch.request.id, name: "Later name"); await rig.capture.work?.value
        }
        let resources = try fixture.task.store.listResources(limit: 10, after: nil)
        let value = try #require(resources.items.first)
        let count = await rig.provider.captureCount
        #expect(rig.capture.messageKey == "capture.saved" && rig.capture.prepareToClose())
        #expect(resources.items.count == 1 && value.metadata.name == "Frozen original" && count == 1)
        #expect(rig.fault.firstInput == firstRequest && value.content.reference == firstRequest.version)
    }

    @Test func twoHundredAndFirstJournalIsReachableAndOldMoreCannotConsumeANewCursor() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let rig = try CapturePreparationRig(fixture, mode: .pass)
        try rig.capture.capture(rig.scene.targets[0]); await rig.capture.work?.value
        let original = try #require(rig.capture.session.current)
        var references: Set<CommitRequestRef> = []
        for index in 0..<201 {
            let batch = CoreCapturedBatch(request: .init(id: UUID(), target: original.request.target, policy: original.request.policy), frames: original.frames)
            let saved = try await rig.capture.bridge.prepare(batch, name: "Capture " + String(index))
            let item = try #require(saved.first); references.insert(item.reference)
        }
        let fresh = CoreCaptureWorkspace(session: CoreCaptureSession(provider: rig.provider, limits: rig.scene.limits),
            bridge: CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library), targets: rig.scene.targets, policy: .init())
        try fresh.reload(); await fresh.work?.value
        let oldGeneration = fresh.listGeneration
        #expect(fresh.journals.count == 200 && fresh.next != nil)
        try fresh.reload(more: true, expectedGeneration: oldGeneration); await fresh.work?.value
        #expect(fresh.journals.count == 201 && fresh.next == nil && Set(fresh.journals.map(\.reference)) == references)
        try fresh.reload(); await fresh.work?.value
        let newGeneration = fresh.listGeneration, current = fresh.journals
        #expect(throws: CoreCaptureError.invalidTarget) { try fresh.reload(more: true, expectedGeneration: oldGeneration) }
        #expect(fresh.listGeneration == newGeneration && fresh.journals == current && fresh.next != nil)
        let all = try await fresh.bridge.reload()
        #expect(all.count == 201 && Set(all.map(\.reference)) == references)
    }
}

@MainActor private struct CapturePreparationRig {
    let scene = CoreSyntheticCaptureScene()
    let provider: CoreSyntheticCaptureProvider
    let fault: CapturePreparationFault
    let capture: CoreCaptureWorkspace
    init(_ fixture: CoreResourceWorkspaceFixture, mode: CapturePreparationFault.Mode, invalid: Bool = false) throws {
        let image = try CoreOCRAdapterFixture.image(["SYNTHETIC PREPARATION"])
        let piece = CoreCapturePixelPiece(nativeID: 1, isWindow: false, coordinateSpace: .sourcePixelsTopLeft,
            sourceRect: CGRect(x: 0, y: 0, width: image.width, height: image.height),
            outputRect: CGRect(x: 0, y: 0, width: image.width, height: image.height), transform: .identity,
            sourceScaleX: invalid ? 0 : 2, sourceScaleY: 2)
        provider = CoreSyntheticCaptureProvider(displays: scene.displays, windows: [scene.window]) { _ in
            [.init(id: UUID(), image: image, capturedAt: .now, outputPixelsPerPoint: 2, pieces: [piece])]
        }
        fault = CapturePreparationFault(fixture.task.store, mode: mode)
        capture = CoreCaptureWorkspace(session: CoreCaptureSession(provider: provider, limits: scene.limits),
            bridge: CoreCapturedResourceBridge(port: fault, library: fixture.task.library), targets: scene.targets, policy: .init())
    }
}

private final class CapturePreparationFault: CapturedImportPort, @unchecked Sendable {
    enum Mode { case rejected, unknownBefore, unknownAfter, pass }
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var mode: Mode
    private var input: CapturedImportInput?
    var firstInput: CapturedImportInput? { lock.lock(); defer { lock.unlock() }; return input }
    init(_ store: TemporaryTaskStore, mode: Mode) { self.store = store; self.mode = mode }
    func set(_ mode: Mode) { lock.lock(); self.mode = mode; lock.unlock() }
    func prepareCapturedImport(_ input: CapturedImportInput, bytes: any ResourceByteSource) throws -> CapturedImportPreparation {
        lock.lock(); if self.input == nil { self.input = input }; let mode = self.mode; lock.unlock()
        switch mode {
        case .rejected: return .rejected(.requestIdentityMismatch)
        case .unknownBefore: return .indeterminate(input.reference)
        case .unknownAfter:
            _ = try store.prepareCapturedImport(input, bytes: bytes); return .indeterminate(input.reference)
        case .pass: return try store.prepareCapturedImport(input, bytes: bytes)
        }
    }
    func readCapturedImport(_ reference: CommitRequestRef) throws -> CapturedImportSnapshot? { try store.readCapturedImport(reference) }
    func listCapturedImports(limit: Int, after: CommitRequestRef?) throws -> CapturedImportPage { try store.listCapturedImports(limit: limit, after: after) }
    func openCapturedImport(_ reference: CommitRequestRef) throws -> ResourceVersionRead { try store.openCapturedImport(reference) }
    func publishCapturedImport(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot> { try store.publishCapturedImport(reference) }
    func resolveCapturedImport(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? { try store.resolveCapturedImport(reference) }
}
