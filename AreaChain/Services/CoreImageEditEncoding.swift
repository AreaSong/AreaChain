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
        switch format {
        case .png: return try png(output)
        }
    }
    private func png(_ output: CoreImageEditOutput) throws -> CoreImageEditEncodedOutput {
        guard output.image.width == output.definition.outputSize.width, output.image.height == output.definition.outputSize.height else {
            throw CoreImageEditError.dimensionsMismatch
        }
        guard let bytes = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
            throw CoreImageEditError.renderingFailed
        }
        CGImageDestinationAddImage(destination, output.image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CoreImageEditError.renderingFailed }
        return .init(bytes: bytes as Data, pixelSize: output.definition.outputSize, mediaType: "image/png", fileExtension: "png")
    }
}
