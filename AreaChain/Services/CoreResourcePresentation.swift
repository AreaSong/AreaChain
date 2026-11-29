import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreResourcePresentation {
    let id = UUID()
    let reference: ContentReference
    let page: Int
    var read: ResourceRead?
    var visual: CoreResourceVisual?
    var errorKey: String?

    static func errorKey(_ error: Error) -> String {
        switch error {
        case ContentSearchError.staleHit: "content.search.stale"
        case ResourceValidation.unsupportedProtection, CoreResourcePreviewError.protectedPDF: "resources.preview.protected"
        case ResourceValidation.corruptBytes, CoreResourcePreviewError.corrupt: "resources.preview.corrupt"
        case ResourceValidation.missingBytes: "resources.preview.missingBytes"
        case ResourceValidation.versionUnavailable: "resources.preview.versionUnavailable"
        case CoreResourcePreviewError.invalidPage: "resources.preview.invalidPage"
        default: "resources.preview.unavailable"
        }
    }
}
