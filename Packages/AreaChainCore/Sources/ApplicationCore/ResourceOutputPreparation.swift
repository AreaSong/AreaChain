import CoreContracts
import Domain
import Foundation

/// 同一资源输出journal的明确来源；不承载任意工作流或执行器。
package enum ResourceOutputPreparationInput: Equatable, Sendable {
    case fileImport(FileImportMember)
    case clipboard(ClipboardRetentionInput)
    case capture(CapturedImportInput)
    case imageEdit(ImageEditPreparationInput)
    package var purpose: String {
        switch self {
        case .fileImport: "fileImport"
        case .clipboard: "clipboard"
        case .capture: "capture"
        case .imageEdit: "imageEdit"
        }
    }
    package var reference: CommitRequestRef {
        switch self {
        case .fileImport(let value): value.request.reference
        case .clipboard(let value): value.reference
        case .capture(let value): value.reference
        case .imageEdit(let value): value.reference
        }
    }
    package var version: ContentVersionRef {
        switch self {
        case .fileImport(let value): value.resource.content.reference
        case .clipboard(let value): value.version
        case .capture(let value): value.version
        case .imageEdit(let value): value.target.version
        }
    }
    package var filename: String {
        switch self {
        case .fileImport(let value): value.resource.content.filename
        case .clipboard(let value): value.filename
        case .capture(let value): value.filename
        case .imageEdit(let value): value.filename
        }
    }
    package var mediaType: String {
        switch self {
        case .fileImport(let value): value.resource.content.mediaType
        case .clipboard(let value): value.mediaType
        case .capture(let value): value.mediaType
        case .imageEdit(let value): value.encoding.mediaType
        }
    }
    package var capture: CaptureProvenance? {
        if case .capture(let value) = self { return value.capture }; return nil
    }
    package var observationID: UUID? {
        if case .clipboard(let value) = self { return value.observation.id }; return nil
    }
    package var source: ContentVersionRef? {
        if case .imageEdit(let value) = self { return value.definition.source }; return nil
    }
    package func request(content: ResourceContentVersion) throws -> LocalResourceRequest {
        switch self {
        case .fileImport(let value):
            guard content == value.resource.content else { throw ResourceValidation.corruptBytes }; return value.request
        case .clipboard(let value): return try value.request(content: content)
        case .capture(let value):
            guard content.reference == value.version, content.capture == value.capture,
                  content.filename.utf8.elementsEqual(value.filename.utf8), content.mediaType.utf8.elementsEqual(value.mediaType.utf8) else {
                throw ResourceValidation.invalidVersion
            }
            return try .init(reference: value.reference, mutation: .create(.init(metadata: value.metadata, content: content)))
        case .imageEdit(let value): return try ImageEditPreparation.request(value, content: content)
        }
    }
}
