import ApplicationCore
import CoreContracts
import CoreGraphics
import Domain
import Foundation
import Observation

/// 查看状态只持有固定源像素和几何，不创建编辑操作或资源提交。
@MainActor @Observable
final class CoreResourceImageSession {
    private(set) var source: ContentVersionRef?
    private(set) var previewID: UUID?
    private(set) var image: CGImage?
    private(set) var imageOrientation: UInt32 = 1
    private(set) var geometry: CoreResourceImageViewerState?
    private(set) var gallery: CoreResourceImageGallery?
    private(set) var messageKey = "image.viewer.loading"
    private(set) var isLoading = false
    private(set) var generation = UUID()
    private var requireActive: (() throws -> Void)?
    private var viewportSize = CGSize(width: 1, height: 1)
    private var backingScale: CGFloat = 1
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    let budget: CoreImageRenderBudget
    var canGoPrevious: Bool {
        guard let source, let gallery, let index = gallery.references.firstIndex(of: source) else { return false }
        return index > 0
    }
    var canGoNext: Bool {
        guard let source, let gallery, let index = gallery.references.firstIndex(of: source) else { return false }
        return index + 1 < gallery.references.count || gallery.hasMore
    }

    init(budget: CoreImageRenderBudget = .init(maximumPixels: 24_000_000, maximumDimension: 12000)) { self.budget = budget }

    func attach(_ read: ResourceRead, previewID: UUID, gallery: CoreResourceImageGallery, resources: CoreResourceSession) {
        close()
        source = read.content.reference; self.previewID = previewID; self.gallery = gallery
        let witness = ResourceLifecycleWitness(read.snapshot.metadata)
        requireActive = { try resources.requireActive(witness) }
        isLoading = true; messageKey = "image.viewer.loading"
        let job = generation, source = read.content.reference, budget = budget
        work = Task { [weak self] in
            do {
                try resources.requireActive(witness)
                let input = try await resources.openImageVersion(source)
                try resources.requireActive(witness)
                try Task.checkCancellation()
                let decode = Task.detached(priority: .userInitiated) {
                    try CoreResourceImageDecoder().decodeForViewing(input, budget: budget)
                }
                let decoded = try await withTaskCancellationHandler { try await decode.value } onCancel: { decode.cancel() }
                try Task.checkCancellation(); try decoded.validateSource()
                try resources.requireActive(witness)
                guard decoded.source == source else { throw CoreResourceFailure.invalidInput }
                guard let self, self.generation == job, self.source == source, self.previewID == previewID else { return }
                self.geometry = try .init(source: source, pixelSize: decoded.pixelSize,
                    viewportSize: self.viewportSize, backingScale: self.backingScale)
                self.image = decoded.image; self.imageOrientation = decoded.originalOrientation
                self.isLoading = false; self.messageKey = "image.viewer.ready"; self.work = nil
            } catch {
                guard let self, self.generation == job else { return }
                self.image = nil; self.geometry = nil; self.isLoading = false; self.work = nil
                self.messageKey = (error as? CoreImageEditError) == .budget ? "image.viewer.budget" : "image.viewer.unavailable"
            }
        }
    }
    func close() {
        generation = UUID(); work?.cancel(); work = nil; isLoading = false
        source = nil; previewID = nil; image = nil; geometry = nil; gallery = nil
        imageOrientation = 1; requireActive = nil
    }
    func updateViewport(size: CGSize, backingScale: CGFloat) throws {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              backingScale.isFinite, backingScale > 0 else { throw CoreResourceFailure.invalidInput }
        guard viewportSize != size || self.backingScale != backingScale else { return }
        viewportSize = size; self.backingScale = backingScale
        try geometry?.updateViewport(size: size, backingScale: backingScale)
    }
    func transform(_ operation: CoreResourceImageViewOperation, amount: CGFloat = 1,
                   point: CGPoint? = nil, delta: CGSize = .zero) throws {
        do { try requireActive?() }
        catch { close(); throw error }
        guard geometry != nil, image != nil, !isLoading else { throw CoreResourceFailure.invalidInput }
        switch operation {
        case .fit: try geometry?.fit()
        case .actual: try geometry?.actualSize()
        case .zoom: try geometry?.zoom(by: amount, anchor: point)
        case .pan: try geometry?.pan(by: delta)
        case .rotate: try geometry?.rotateClockwise()
        case .previous, .next: throw CoreResourceFailure.invalidInput
        }
        messageKey = "image.viewer.ready"
    }
    func reportFailure(_ key: String) { messageKey = key }
}
