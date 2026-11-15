import ApplicationCore
import Domain
import Foundation

enum CoreImageOutputParameters {
    @MainActor static func draftEncoding(_ draft: CoreImageEditDraft) throws -> ImageOutputEncoding {
        let format = draft.field(.format), jpeg = format == "jpeg"
        let quality = draft.field(.jpegQuality), background = draft.field(.jpegBackground)
        return try encoding(format: format.isEmpty ? nil : format,
            quality: jpeg && !quality.isEmpty ? quality : nil, background: jpeg && !background.isEmpty ? background : nil)
    }
    static func encoding(format: String?, quality: String? = nil, background: String? = nil) throws -> ImageOutputEncoding {
        switch format ?? "png" {
        case "png":
            guard quality == nil, background == nil else { throw CoreResourceDeliveryFailure.invalidInput }
            return .png
        case "jpeg":
            guard let quality, let number = Double(quality), let background else { throw CoreResourceDeliveryFailure.invalidInput }
            let parts = background.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 3 else { throw CoreResourceDeliveryFailure.invalidInput }
            let components = try parts.map { part -> UInt8 in
                guard let value = UInt8(part) else { throw CoreResourceDeliveryFailure.invalidInput }; return value
            }
            return try .jpeg(.init(quality: number, background: .init(red: components[0], green: components[1], blue: components[2], alpha: 255)))
        default: throw CoreResourceDeliveryFailure.invalidInput
        }
    }
}
