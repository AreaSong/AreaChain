import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreImageEditPublicationTests {
    @Test func sameRequestCannotReplaceTheCachedTargetPlanFilenameOrRenderEvidence() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let saved = try await fixture.importFile(fixture.file("publication.png", fixture.image()), name: "Publication fixed source")
        let source = try CoreImageEditSourceLoader(resources: fixture.task.store).open(saved.content.reference,
            budget: .init(maximumPixels: 100_000, maximumDimension: 1000))
        let draft = try CoreImageEditDraft(source: saved.content.reference, originalSize: source.normalizedSize, baseline: source.baseline)
        let first = try CoreImageEditSavePreparation.operation(draft.submission(), mode: .copy, format: .png, name: "First payload", at: .now)
        let rendered = try CoreImageEditRenderer().render(first.submission.definition, input: source.input,
            budget: .init(maximumPixels: 100_000, maximumDimension: 1000))
        let count = ImageEditEncodeCount()
        let bridge = CoreImageEditPublication(port: fixture.task.store, encoder: { output, format in
            count.increment(); return try CoreImageEditEncoder().encode(output, format: format)
        })
        let original = try await bridge.prepare(first, rendered: rendered)
        let old = first.target.metadata
        let renamed = try ResourceMetadata(reference: old.reference, name: "Different payload", notes: old.notes,
            createdAt: old.createdAt, modifiedAt: old.modifiedAt)
        let newTarget = ImageEditTarget.createCopy(metadata: renamed, version: first.target.version)
        let targetChanged = CoreImageEditSaveOperation(reference: first.reference, submission: first.submission,
            format: first.format, target: newTarget, filename: first.filename)
        await #expect(throws: CoreImageEditPublicationFailure.identityMismatch) { _ = try await bridge.prepare(targetChanged, rendered: rendered) }
        try draft.append(.rotateClockwise90)
        let newSubmission = try draft.submission()
        let planChanged = CoreImageEditSaveOperation(reference: first.reference, submission: newSubmission,
            format: first.format, target: first.target, filename: first.filename)
        let newPixels = try CoreImageEditRenderer().render(newSubmission.definition, input: source.input,
            budget: .init(maximumPixels: 100_000, maximumDimension: 1000))
        await #expect(throws: CoreImageEditPublicationFailure.identityMismatch) { _ = try await bridge.prepare(planChanged, rendered: newPixels) }
        let fileChanged = CoreImageEditSaveOperation(reference: first.reference, submission: first.submission,
            format: first.format, target: first.target, filename: "different.png")
        await #expect(throws: CoreImageEditPublicationFailure.identityMismatch) { _ = try await bridge.prepare(fileChanged, rendered: rendered) }
        let evidenceChanged = CoreImageEditOutput(definition: rendered.definition, originalOrientation: 2,
            image: rendered.image, actualFontPostScriptNames: rendered.actualFontPostScriptNames)
        await #expect(throws: CoreImageEditPublicationFailure.identityMismatch) { _ = try await bridge.prepare(first, rendered: evidenceChanged) }
        let replacementPlan = try ImageEditDefinition(source: saved.content.reference, originalSize: source.normalizedSize,
            operations: [.redact(.init(rect: .init(x: 0, y: 0, width: source.normalizedSize.width,
                height: source.normalizedSize.height), red: 0, green: 0, blue: 255))])
        let replacementOutput = try CoreImageEditRenderer().render(replacementPlan, input: source.input,
            budget: .init(maximumPixels: 100_000, maximumDimension: 1000))
        let sameHeader = CoreImageEditOutput(definition: rendered.definition, originalOrientation: rendered.originalOrientation,
            image: replacementOutput.image, actualFontPostScriptNames: rendered.actualFontPostScriptNames)
        let fresh = CoreImageEditPublication(port: fixture.task.store)
        await #expect(throws: CoreImageEditPublicationFailure.identityMismatch) { _ = try await fresh.prepare(targetChanged, rendered: rendered) }
        #expect(!fresh.isProtected(first.reference))
        await #expect(throws: CoreImageEditPublicationFailure.identityMismatch) { _ = try await fresh.publish(first.reference, retry: true) }
        let wrongInput = try CoreImageEditPublication.input(targetChanged, rendered: rendered)
        await #expect(throws: CoreImageEditPublicationFailure.identityMismatch) {
            _ = try await fresh.publish(first.reference, retry: true, expectedInput: wrongInput)
        }
        #expect(fresh.snapshots[first.reference] == nil)
        let beforeCorrect = try fixture.task.store.listResources(limit: 10, after: nil)
        #expect(beforeCorrect.items.count == 1)
        let authoritative = try await fresh.prepare(first, rendered: rendered)
        #expect(authoritative.input == original.input)
        let correct = try await fresh.publish(first.reference, retry: true, expectedInput: original.input)
        #expect(correct?.metadata.name == "First payload")
        await #expect(throws: CoreImageEditPublicationFailure.identityMismatch) {
            _ = try await fresh.publish(first.reference, retry: true, expectedInput: wrongInput)
        }
        let retained = try await bridge.prepare(first, rendered: sameHeader)
        #expect(count.value == 1)
        #expect(retained.input == original.input && retained.request == original.request)
        let savedCopy = try await bridge.publish(first.reference, retry: true)
        #expect(savedCopy?.metadata.name == "First payload")
        let all = try fixture.task.store.listResources(limit: 10, after: nil)
        #expect(all.items.count == 2)
    }
}

private final class ImageEditEncodeCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
