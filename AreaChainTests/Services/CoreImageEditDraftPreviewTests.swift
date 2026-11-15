import ApplicationCore
import CoreGraphics
import Domain
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreImageEditDraftPreviewTests {
    @Test func realFixedSourceLoadsFullDimensionsAndOperationsUseTheCurrentCanvasWithUndoRedo() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let png = try CoreOCRAdapterFixture.png(CoreOCRAdapterFixture.image([], width: 2501, height: 3))
        let saved = try await fixture.importFile(fixture.file("full-edit.png", png), name: "Fixed edit source")
        let source = try CoreImageEditSourceLoader(resources: fixture.task.store).open(saved.content.reference,
            budget: .init(maximumPixels: 1_000_000, maximumDimension: 4096))
        #expect(source.input.content.reference == saved.content.reference && source.normalizedSize.width == 2501)
        let draft = try CoreImageEditDraft(source: saved.content.reference, originalSize: source.normalizedSize, baseline: source.baseline)
        let initial = draft.generation
        try draft.append(.rotateClockwise90)
        try draft.append(.crop(.init(x: 0, y: 0, width: 2, height: 5)))
        let definition = try draft.definition()
        #expect(definition.outputSize.width == 2 && definition.outputSize.height == 5 && draft.generation != initial)
        draft.undo(); let rotated = try draft.definition()
        #expect(rotated.outputSize.width == 3 && rotated.outputSize.height == 2501 && draft.canRedo)
        draft.redo(); let redone = try draft.definition()
        #expect(redone == definition && draft.isDirty && draft.hasUnacknowledgedInput)
    }

    @Test func latePreviewCannotReplaceNewOperationsEvenWhenTheUserReturnsToTheSamePlan() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let saved = try await fixture.importFile(fixture.file("preview.png", fixture.image()), name: "Preview source")
        let barrier = CoreSearchBarrier(); defer { barrier.release() }
        let session = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, renderer: { definition, input, budget in
                barrier.pause(); return try CoreImageEditRenderer().render(definition, input: input, budget: budget)
            })
        try session.open(saved.content.reference); await session.work?.value
        let draft = try #require(session.activeDraft)
        let command = "/image preview"
        session.commandBuffer.text = command
        try session.preview(command: session.commandBuffer.capture(command)); try await barrier.wait()
        try session.append(.rotateClockwise90); try session.undo()
        let current = try draft.definition()
        #expect(current.operations.isEmpty && draft.hasUnacknowledgedInput)
        session.commandBuffer.text = "later input"
        barrier.release(); await session.work?.value
        #expect(draft.preview == nil && session.messageKey == "image.edit.changed" && session.commandBuffer.text == "later input")
    }

    @Test func closeInvalidatesAnInFlightPreviewWithoutDroppingTheDraftOrReopeningTheEditor() async throws {
        let fixture = try CoreResourceWorkspaceFixture(); defer { fixture.close() }
        let saved = try await fixture.importFile(fixture.file("closed-preview.png", fixture.image()), name: "Close source")
        let barrier = CoreSearchBarrier(); defer { barrier.release() }
        let session = CoreImageEditSession(resources: fixture.task.store, library: fixture.task.library,
            commandBuffer: fixture.task.session.commandBuffer, renderer: { definition, input, budget in
                barrier.pause(); return try CoreImageEditRenderer().render(definition, input: input, budget: budget)
            })
        try session.open(saved.content.reference); await session.work?.value
        try session.append(.rotateClockwise90)
        let draft = try #require(session.activeDraft)
        try session.preview(); try await barrier.wait()
        session.closeEditor(); barrier.release(); await session.work?.value
        #expect(session.selected == nil && session.drafts[saved.content.reference] === draft && draft.preview == nil)
        #expect(draft.isDirty && !session.prepareToClose())
    }
}
