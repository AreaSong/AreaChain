import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreOCRPendingProjection: Identifiable, Equatable {
    let job: OCRJobRef
    let request: CommitRequestRef
    let source: ContentVersionRef
    let page: Int
    let operationKey: String
    var id: OCRJobRef { job }
    var operationLabel: String { String(job.invocation.rawValue.uuidString.prefix(8)) }
}

extension CoreOCRSession {
    func pendingProjection(_ reference: OCRJobRef) -> CoreOCRPendingProjection? {
        guard let value = pending[reference] else { return nil }
        let key: String
        switch value.request.mutation {
        case .create: key = "ocr.pending.create"
        case .edit(let mutation):
            switch mutation.edit {
            case .recordPage: key = "ocr.pending.result"
            case .revisePage: key = "ocr.pending.correction"
            case .resume: key = "ocr.pending.resume"
            case .bindTarget: key = "ocr.pending.output"
            }
        }
        let input = value.sourcePage
        return .init(job: reference, request: value.request.reference, source: input.source, page: input.page, operationKey: key)
    }
    func visiblePending(source: ContentVersionRef) -> [CoreOCRPendingProjection] {
        pendingJobs.compactMap(pendingProjection).filter { $0.source == source }
    }
}
