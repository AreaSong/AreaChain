import ApplicationCore
import CoreContracts
import CoreGraphics
import Domain
import Foundation
import ImageIO

struct CoreResourceImageHeader: Equatable, Sendable {
    let source: ContentVersionRef
    let encodedSize: ImagePixelSize
    let pixelSize: ImagePixelSize
    let originalOrientation: UInt32
    let frameCount: Int
}
struct CoreResourceViewingImage: @unchecked Sendable {
    let source: ContentVersionRef
    let image: CGImage
    let pixelSize: ImagePixelSize
    let encodedPixelSize: ImagePixelSize
    let originalOrientation: UInt32
    let validateSource: @Sendable () throws -> Void
}
struct CoreResourceDecodedRaster {
    let header: CoreResourceImageHeader
    var raster: CoreImageEditRaster
    let validateSource: @Sendable () throws -> Void
}

private struct CoreResourceRawImage {
    let header: CoreResourceImageHeader
    let image: CGImage
    let validateSource: @Sendable () throws -> Void
}

/// 原始完整解码共用有界输入与header；查看保ImageIO像素，编辑另外选择既有sRGB8工作格式。
struct CoreResourceImageDecoder: Sendable {
    func decodeForViewing(_ input: ResourceVersionRead, budget: CoreImageRenderBudget) throws -> CoreResourceViewingImage {
        let raw = try decodeRaw(input, budget: budget)
        return .init(source: raw.header.source, image: raw.image, pixelSize: raw.header.pixelSize,
            encodedPixelSize: raw.header.encodedSize, originalOrientation: raw.header.originalOrientation, validateSource: raw.validateSource)
    }
    func decodeRaster(_ input: ResourceVersionRead, budget: CoreImageRenderBudget) throws -> CoreResourceDecodedRaster {
        let raw = try decodeRaw(input, budget: budget)
        let raster = try CoreImageEditRaster(image: raw.image).oriented(raw.header.originalOrientation)
        try raw.validateSource()
        return .init(header: raw.header, raster: raster, validateSource: raw.validateSource)
    }
    private func decodeRaw(_ input: ResourceVersionRead, budget: CoreImageRenderBudget) throws -> CoreResourceRawImage {
        guard input.content.byteCount == input.source.byteCount else { throw CoreImageEditError.invalidSource }
        let context = CoreResourceImageInputContext(source: input.source, checkCancellation: { try Task.checkCancellation() })
        do {
            try context.verifyDigest(input.content.digest)
            guard input.content.mediaType.hasPrefix("image/"),
                  let source = CGImageSourceCreateWithDataProvider(try context.provider(), nil), CGImageSourceGetCount(source) == 1 else {
                throw CoreImageEditError.unsupportedFormat
            }
            let header = try Self.header(from: source, reference: input.content.reference, budget: budget)
            // 查看不转工作位深/色彩；EXIF归一尺寸描述投影，由查看宿主处理原图坐标变换。
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  image.width == header.encodedSize.width, image.height == header.encodedSize.height else { throw CoreImageEditError.dimensionsMismatch }
            try context.check()
            return .init(header: header, image: image, validateSource: {
                do { try context.check() }
                catch let error as CoreResourceImageInputError { throw Self.inputError(error) }
            })
        } catch let error as CoreResourceImageInputError { throw Self.inputError(error) }
    }
    static func header(from source: CGImageSource, reference: ContentVersionRef, budget: CoreImageRenderBudget? = nil,
                       missingHeaderError: CoreImageEditError = .renderingFailed) throws -> CoreResourceImageHeader {
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw missingHeaderError }
        if let budget { try budget.validate(width: width, height: height) }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        guard (1...8).contains(orientation) else { throw CoreImageEditError.unsupportedOrientation }
        let encoded = try ImagePixelSize(width: width, height: height)
        let normalized = try ImagePixelSize(width: orientation >= 5 ? height : width, height: orientation >= 5 ? width : height)
        return .init(source: reference, encodedSize: encoded, pixelSize: normalized,
            originalOrientation: orientation, frameCount: CGImageSourceGetCount(source))
    }
    private static func inputError(_ error: CoreResourceImageInputError) -> CoreImageEditError {
        switch error {
        case .invalidSource: .invalidSource
        case .corrupt: .renderingFailed
        }
    }
}
