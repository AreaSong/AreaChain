import ApplicationCore
import CoreGraphics
import Domain
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct CoreImageEditEncodedOutput: Sendable {
    let bytes: Data
    let pixelSize: ImagePixelSize
    let mediaType: String
    let fileExtension: String
}

/// 编码选择显式必填，不复制源EXIF、OCR、plan或其它源文件metadata。
struct CoreImageEditEncoder: Sendable {
    func encode(_ output: CoreImageEditOutput, format: ImageOutputEncoding) throws -> CoreImageEditEncodedOutput {
        guard output.image.width == output.definition.outputSize.width, output.image.height == output.definition.outputSize.height else {
            throw CoreImageEditError.dimensionsMismatch
        }
        let image: CGImage, type: UTType, properties: CFDictionary?
        switch format {
        case .png: image = output.image; type = .png; properties = nil
        case .jpeg(let options):
            image = try flattenedImage(output.image, background: options.background); type = .jpeg
            properties = [kCGImageDestinationLossyCompressionQuality: options.quality] as CFDictionary
        }
        try Task.checkCancellation()
        guard let bytes = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil) else {
            throw CoreImageEditError.renderingFailed
        }
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { throw CoreImageEditError.renderingFailed }
        return .init(bytes: bytes as Data, pixelSize: output.definition.outputSize, mediaType: format.mediaType, fileExtension: format.fileExtension)
    }
    /// 工作像素为预乘sRGB8；显式先合成背景，避免由JPEG编码器猜测透明像素颜色。
    func flattenedImage(_ image: CGImage, background: ImageRGBA8) throws -> CGImage {
        guard background.alpha == 255 else { throw ResourceValidation.invalidMetadata }
        var raster = try CoreImageEditRaster(image: image)
        let color = [Int(background.red), Int(background.green), Int(background.blue)]
        for y in 0..<raster.height {
            try Task.checkCancellation()
            for x in 0..<raster.width {
                let offset = (y * raster.width + x) * 4, remaining = 255 - Int(raster.bytes[offset + 3])
                for component in 0..<3 {
                    raster.bytes[offset + component] = UInt8(min(255, Int(raster.bytes[offset + component]) +
                        (color[component] * remaining + 127) / 255))
                }
                raster.bytes[offset + 3] = 255
            }
        }
        return try raster.image()
    }
}
