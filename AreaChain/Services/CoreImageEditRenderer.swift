import ApplicationCore
import CoreGraphics
import Domain
import Foundation
import ImageIO

enum CoreImageEditError: Error, Equatable {
    case invalidSource, unsupportedFormat, unsupportedOrientation, dimensionsMismatch, budget, renderingFailed, fontUnavailable, textDoesNotFit
}
struct CoreImageRenderBudget: Sendable {
    let maximumPixels: Int
    let maximumDimension: Int
    func validate(width: Int, height: Int) throws {
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, width > 0, height > 0, maximumPixels > 0, maximumDimension > 0,
              width <= maximumDimension, height <= maximumDimension, pixels <= maximumPixels else { throw CoreImageEditError.budget }
    }
}
struct CoreImageEditOutput: @unchecked Sendable {
    let definition: ImageEditDefinition
    let originalOrientation: UInt32
    let image: CGImage
    let actualFontPostScriptNames: [String]
    let workingPixelFormat = "sRGB8-premultiplied-RGBA"
}

/// 只消费固定版本受管读取；返回像素与定义，不编码文件、不写资源或默认选择保存目标。
struct CoreImageEditRenderer: Sendable {
    func render(_ definition: ImageEditDefinition, input: ResourceVersionRead, budget: CoreImageRenderBudget) throws -> CoreImageEditOutput {
        guard input.content.reference == definition.source, input.content.byteCount == input.source.byteCount else { throw CoreImageEditError.invalidSource }
        try budget.validate(width: definition.originalSize.width, height: definition.originalSize.height)
        let context = CoreResourceImageInputContext(source: input.source, checkCancellation: { try Task.checkCancellation() })
        do {
            try context.verifyDigest(input.content.digest)
            let decoded = try decode(input: input, provider: context.provider(), budget: budget)
            var raster = try CoreImageEditRaster(image: decoded.image).oriented(decoded.orientation)
            guard raster.width == definition.originalSize.width, raster.height == definition.originalSize.height else {
                throw CoreImageEditError.dimensionsMismatch
            }
            var fonts = Set<String>()
            for operation in definition.operations {
                try Task.checkCancellation()
                switch operation {
                case .crop(let rect): raster = try raster.cropped(rect)
                case .rotateClockwise90: raster = try raster.oriented(6)
                case .redact(let value): try raster.redact(value)
                case .arrow(let value): try raster.arrow(value)
                case .text(let value): fonts.formUnion(try raster.text(value))
                }
            }
            try context.check()
            guard raster.width == definition.outputSize.width, raster.height == definition.outputSize.height else {
                throw CoreImageEditError.dimensionsMismatch
            }
            return try .init(definition: definition, originalOrientation: decoded.orientation, image: raster.image(),
                actualFontPostScriptNames: fonts.sorted())
        } catch let error as CoreResourceImageInputError {
            switch error {
            case .invalidSource: throw CoreImageEditError.invalidSource
            case .corrupt: throw CoreImageEditError.renderingFailed
            }
        }
    }

    private func decode(input: ResourceVersionRead, provider: CGDataProvider,
                        budget: CoreImageRenderBudget) throws -> (image: CGImage, orientation: UInt32) {
        guard input.content.mediaType.hasPrefix("image/"), let source = CGImageSourceCreateWithDataProvider(provider, nil),
              CGImageSourceGetCount(source) == 1 else { throw CoreImageEditError.unsupportedFormat }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw CoreImageEditError.renderingFailed }
        try budget.validate(width: width, height: height)
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        guard (1...8).contains(orientation) else { throw CoreImageEditError.unsupportedOrientation }
        // 编辑解码不经过thumbnail接口；必须取得编码原图的完整像素尺寸，再做方向归一。
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == width, image.height == height else { throw CoreImageEditError.dimensionsMismatch }
        return (image, orientation)
    }
}
