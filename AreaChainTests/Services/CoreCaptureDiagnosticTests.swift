import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreCaptureDiagnosticTests {
    @Test(arguments: [CoreSCKCaptureDiagnostic.Stage.registration, .targetLookup, .filterSetup, .capture, .postvalidation])
    func originalTypedStageAndSystemCodeSurviveFailureWithoutPublishingOrFallback(stage: CoreSCKCaptureDiagnostic.Stage) async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let scene = CoreSyntheticCaptureScene(), ordinary = scene.provider(), count = DiagnosticCleanupCount()
        let underlying = NSError(domain: NSCocoaErrorDomain, code: 260, userInfo: [NSLocalizedDescriptionKey: "PRIVATE SYNTHETIC DESCRIPTION"])
        let diagnostic = CoreSCKCaptureDiagnostic(stage: stage, reason: .platformFailure, failure: .unavailable, underlying: underlying)
        let failing = DiagnosticCaptureProvider(diagnostic: diagnostic)
        let capture = CoreCaptureWorkspace(session: CoreCaptureSession(provider: ordinary, limits: scene.limits),
            bridge: CoreCapturedResourceBridge(port: fixture.task.store, library: fixture.task.library), targets: scene.targets, policy: .init(),
            ownWindowSource: { _ in
                if stage == .registration || stage == .targetLookup {
                    throw CoreCaptureOwnWindowFailure(diagnostic: diagnostic, failure: .unavailable,
                        cleanup: .init(candidateClosed: true, finishCount: 1))
                }
                return .init(target: .window(scene.window), provider: failing, finish: {
                    count.finishes += 1
                    return .init(candidateClosed: true, finishCount: count.finishes)
                })
            })
        let workspace = CoreWorkspaceSession(tasks: fixture.task.session, records: fixture.records, objects: fixture.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), resources: fixture.resources, capture: capture)
        fixture.task.session.commandBuffer.text = "/capture own-window"
        #expect(!workspace.submit("/capture own-window")); await capture.work?.value
        let original = try #require(capture.lastDiagnostic)
        #expect(original == diagnostic && original.underlyingDomain == NSCocoaErrorDomain && original.underlyingCode == 260)
        #expect(!String(describing: original).contains("PRIVATE SYNTHETIC DESCRIPTION"))
        #expect(capture.ownCleanup == .init(candidateClosed: true, finishCount: 1))
        #expect(capture.messageKey == "capture.failed" && fixture.task.session.commandBuffer.text == "/capture own-window")
        let resources = try fixture.task.store.listResources(limit: 10, after: nil)
        let journals = try fixture.task.store.listCapturedImports(limit: 10, after: nil)
        let ordinaryCalls = await ordinary.captureCount
        #expect(resources.items.isEmpty && journals.items.isEmpty && capture.session.captures.isEmpty && ordinaryCalls == 0)
        let expectedFinishes = stage == .registration || stage == .targetLookup ? 0 : 1
        #expect(count.finishes == expectedFinishes)
    }

    @Test func onlyFiniteMatchedFrameChangesProjectTheTwoRectanglesWithoutOtherFields() throws {
        let expected = CGRect(x: 40, y: 40, width: 640, height: 360)
        let actual = CGRect(x: 41, y: 40, width: 640, height: 360)
        let diagnostic = CoreSCKCaptureDiagnostic(stage: .targetLookup, reason: .platformFrameChanged, failure: .targetChanged,
            frameChange: .init(expected: expected, actual: actual))
        let text = try #require(CoreCaptureWorkspace.diagnosticJSON(diagnostic, cleanup: .init(candidateClosed: true, finishCount: 1)))
        let data = try #require(text.data(using: .utf8))
        let decoded = try JSONSerialization.jsonObject(with: data)
        let fields = try #require(decoded as? [String: Any])
        #expect(Set(fields.keys) == ["stage", "reason", "expectedFrame", "actualFrame", "candidateClosed", "finishCount"])
        let first = try #require(fields["expectedFrame"] as? [String: Double])
        let second = try #require(fields["actualFrame"] as? [String: Double])
        #expect(first == ["x": 40, "y": 40, "width": 640, "height": 360])
        #expect(second == ["x": 41, "y": 40, "width": 640, "height": 360])
        let invalid = CoreSCKCaptureDiagnostic(stage: .targetLookup, reason: .platformFrameChanged, failure: .targetChanged,
            frameChange: .init(expected: expected, actual: CGRect(x: CGFloat.infinity, y: 40, width: 640, height: 360)))
        #expect(invalid.expectedFrame == nil && invalid.actualFrame == nil)
        let unrelated = CoreSCKCaptureDiagnostic(stage: .capture, reason: .platformFailure, failure: .unavailable,
            frameChange: .init(expected: expected, actual: actual))
        #expect(unrelated.expectedFrame == nil && unrelated.actualFrame == nil)
    }

    @Test func unknownErrorDomainsAndDescriptionsAreNeverKeptInTheDiagnostic() {
        let error = NSError(domain: "PRIVATE SYNTHETIC DOMAIN", code: 123, userInfo: [NSLocalizedDescriptionKey: "PRIVATE SYNTHETIC BODY"])
        let diagnostic = CoreSCKCaptureDiagnostic(stage: .capture, reason: .platformFailure, failure: .unavailable, underlying: error)
        #expect(diagnostic.underlyingDomain == nil && diagnostic.underlyingCode == nil)
        #expect(!String(describing: diagnostic).contains("PRIVATE SYNTHETIC"))
    }
}

private struct DiagnosticCaptureProvider: CoreCaptureProvider {
    let diagnostic: CoreSCKCaptureDiagnostic
    func capture(_ request: CoreCaptureRequest, limits: CoreCaptureLimits,
                 cancellation: CoreCaptureCancellation) async throws -> CoreCapturedBatch { throw diagnostic }
}
@MainActor private final class DiagnosticCleanupCount { var finishes = 0 }
