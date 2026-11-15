import ApplicationCore
import CoreContracts
import CoreGraphics
import Domain
import Foundation
import ImageIO

struct CoreImageEditOpenedSource: Sendable {
    let input: ResourceVersionRead
    let baseline: ResourceSnapshot
    let normalizedSize: ImagePixelSize
    let originalOrientation: UInt32
}

/// 原版本只读，当前metadata仅作为后续CAS基线；历史fixed输入不被current替换。
struct CoreImageEditSourceLoader: Sendable {
    let resources: any ResourcePersistencePort
    func open(_ reference: ContentVersionRef, budget: CoreImageRenderBudget) throws -> CoreImageEditOpenedSource {
        guard let baseline = try resources.readResource(reference.object), baseline.metadata.reference.object == reference.object,
              baseline.metadata.protection == .ordinary else { throw CoreImageEditError.invalidSource }
        let input = try resources.openResourceVersion(reference)
        guard input.content.reference == reference, input.content.mediaType.hasPrefix("image/") else { throw CoreImageEditError.invalidSource }
        let context = CoreResourceImageInputContext(source: input.source, checkCancellation: { try Task.checkCancellation() })
        do {
            try context.verifyDigest(input.content.digest)
            guard let source = CGImageSourceCreateWithDataProvider(try context.provider(), nil), CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw CoreImageEditError.unsupportedFormat }
            try budget.validate(width: width, height: height)
            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
            guard (1...8).contains(orientation) else { throw CoreImageEditError.unsupportedOrientation }
            let size = try ImagePixelSize(width: orientation >= 5 ? height : width, height: orientation >= 5 ? width : height)
            try context.check()
            return .init(input: input, baseline: baseline, normalizedSize: size, originalOrientation: orientation)
        } catch let error as CoreResourceImageInputError {
            throw error == .invalidSource ? CoreImageEditError.invalidSource : CoreImageEditError.renderingFailed
        }
    }
}
