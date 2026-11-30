import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreResourceRetainedHistory { case ocr, image }

struct CoreResourcePresentation {
    var id = UUID()
    let reference: ContentReference
    let page: Int
    var searchSource: CoreSearchSource? = nil
    var inspection: ObjectRevisionRef? = nil
    var history: CoreResourceRetainedHistory? = nil
    var isReadOnly: Bool { inspection != nil || history != nil }
    var read: ResourceRead?
    var visual: CoreResourceVisual?
    var errorKey: String?

    static func errorKey(_ error: Error) -> String {
        switch error {
        case ContentSearchError.staleHit: "content.search.stale"
        case ContentSearchError.unavailableTag: "content.search.unavailableTag"
        case ResourceValidation.unsupportedProtection, CoreResourcePreviewError.protectedPDF: "resources.preview.protected"
        case ResourceValidation.corruptBytes, CoreResourcePreviewError.corrupt: "resources.preview.corrupt"
        case ResourceValidation.missingBytes: "resources.preview.missingBytes"
        case ResourceValidation.versionUnavailable: "resources.preview.versionUnavailable"
        case CoreResourcePreviewError.invalidPage: "resources.preview.invalidPage"
        default: "resources.preview.unavailable"
        }
    }
}
