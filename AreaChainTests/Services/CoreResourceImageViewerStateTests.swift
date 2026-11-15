import CoreContracts
import CoreGraphics
import Domain
import Foundation
import Testing
@testable import AreaChain

struct CoreResourceImageViewerStateTests {
    @Test func fitAndActualPixelsDistinguishLogicalPointsFromBackingPixels() throws {
        var state = try makeState()
        let source = state.source
        #expect(state.mode == .fit && state.scale == 0.25)
        #expect(state.displayedSize == CGSize(width: 100, height: 50) && state.imageFrame.origin == CGPoint(x: 0, y: 25))
        try state.actualSize()
        #expect(state.mode == .actual && state.scale == 0.5 && state.backingPixelsPerImagePixel == 1)
        #expect(state.displayedSize == CGSize(width: 200, height: 100))
        let expectedSize = try ImagePixelSize(width: 400, height: 200)
        #expect(state.source == source && state.pixelSize == expectedSize)
    }
    @Test func panClampsBothEdgesAndImagesThatFitCannotDriftIntoEmptySpace() throws {
        var state = try makeState(backing: 1)
        try state.actualSize(); try state.pan(by: .init(width: 1_000, height: 1_000))
        #expect(state.panOffset == CGSize(width: 150, height: 50))
        try state.pan(by: .init(width: -2_000, height: -2_000))
        #expect(state.panOffset == CGSize(width: -150, height: -50))
        try state.fit(); try state.pan(by: .init(width: 1_000, height: -1_000))
        #expect(state.panOffset == .zero && state.mode == .fit)
    }
    @Test func zoomPreservesTheImagePointUnderThePointerWhenNoBoundaryClampsIt() throws {
        var state = try makeState()
        let anchor = CGPoint(x: 60, y: 50), imagePoint = try state.imagePoint(at: .init(x: 60, y: 50))
        #expect(imagePoint == CGPoint(x: 240, y: 100))
        try state.zoom(by: 2, anchor: anchor)
        #expect(state.mode == .custom && state.scale == 0.5 && state.panOffset == CGSize(width: -10, height: 0))
        #expect(try state.imagePoint(at: anchor) == imagePoint)
        #expect(try state.viewportPoint(for: imagePoint) == anchor)
    }
    @Test func backingAndViewportChangesPreserveActualOrCustomPhysicalMagnification() throws {
        var state = try makeState(size: .init(width: 400, height: 400), backing: 1)
        try state.actualSize(); try state.pan(by: .init(width: 20, height: 10))
        let point = try state.imagePoint(at: .init(x: 50, y: 50))
        try state.updateViewport(size: .init(width: 100, height: 100), backingScale: 2)
        #expect(state.scale == 0.5 && state.backingPixelsPerImagePixel == 1)
        #expect(state.panOffset == CGSize(width: 10, height: 5))
        #expect(try state.imagePoint(at: .init(x: 50, y: 50)) == point)
        try state.updateViewport(size: .init(width: 120, height: 120), backingScale: 2)
        #expect(try state.imagePoint(at: .init(x: 60, y: 60)) == point)
        try state.zoom(by: 2)
        let ratio = state.backingPixelsPerImagePixel
        try state.updateViewport(size: .init(width: 120, height: 120), backingScale: 1)
        #expect(state.mode == .custom && state.backingPixelsPerImagePixel == ratio)
        try state.fit(); try state.updateViewport(size: .init(width: 200, height: 100), backingScale: 1)
        #expect(state.mode == .fit && state.scale == 0.25 && state.panOffset == .zero)
    }
    @Test func quarterTurnsSwapTheBoundsWithoutChangingSourceAndKeepTheCenterFocalPoint() throws {
        var state = try makeState(backing: 1)
        try state.actualSize(); try state.pan(by: .init(width: 20, height: 10))
        let original = state, focal = try state.imagePoint(at: .init(x: 50, y: 50)), point = CGPoint(x: 123.5, y: 98.25)
        try state.rotateClockwise()
        #expect(state.quarterTurns == 1 && state.displayedSize == CGSize(width: 200, height: 400))
        #expect(state.panOffset == CGSize(width: -10, height: 20))
        #expect(try state.imagePoint(at: .init(x: 50, y: 50)) == focal)
        #expect(try state.imagePoint(at: state.viewportPoint(for: point)) == point)
        for _ in 0..<3 { try state.rotateClockwise() }
        #expect(state == original)
    }
    @Test func invalidGeometryFailsAtomicallyInsteadOfPublishingNaNOrAZeroScale() throws {
        var state = try makeState(), unchanged = state
        #expect(throws: CoreResourceImageViewerError.invalidScale) { try state.zoom(by: 0) }
        #expect(throws: CoreResourceImageViewerError.invalidScale) { try state.zoom(by: .infinity) }
        #expect(throws: CoreResourceImageViewerError.invalidGeometry) { try state.pan(by: .init(width: CGFloat.nan, height: 0)) }
        #expect(throws: CoreResourceImageViewerError.invalidGeometry) { try state.updateViewport(size: .zero, backingScale: 2) }
        #expect(state == unchanged)
        try state.actualSize(); unchanged = state
        #expect(throws: CoreResourceImageViewerError.invalidGeometry) { try state.updateViewport(size: .init(width: 100, height: 100), backingScale: 0) }
        #expect(state == unchanged)
    }
    private func makeState(size: ImagePixelSize? = nil, backing: CGFloat = 2) throws -> CoreResourceImageViewerState {
        try .init(source: .init(object: .init(library: .fresh(), object: .fresh()), contentRevision: .fresh()),
            pixelSize: size ?? .init(width: 400, height: 200), viewportSize: .init(width: 100, height: 100), backingScale: backing)
    }
}
