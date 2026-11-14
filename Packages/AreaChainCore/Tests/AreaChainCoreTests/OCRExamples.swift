import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum OCRExamples {
    static func definition(pages: Int = 3, source: ContentVersionRef? = nil) throws -> OCRJobDefinition {
        let version = source ?? ContentVersionRef(object: DomainExamples.numberedObject(40_000), contentRevision: .fresh())
        return try .init(reference: .init(library: DomainExamples.scope.library, invocation: .fresh()),
            pages: (1...pages).map { try .init(source: version, page: $0) }, configuration: configuration(), createdAt: DomainExamples.instant(10))
    }
    static func configuration(languages: [String] = ["zh-Hans", "en-US"]) throws -> OCRConfiguration {
        try .init(engineIdentifier: "synthetic.engine", engineRevision: 3, languages: languages)
    }
    static func result(_ definition: OCRJobDefinition, ordinal: Int, state: OCRPageResultState = .recognized,
                       text: String = "识别 text") throws -> OCRPageResult {
        try .init(input: definition.pages[ordinal], configuration: definition.configuration, attempt: UUID(), state: state,
            observations: state == .recognized ? [.init(text: text, confidence: 0.8,
                bounds: .init(x: 0.1, y: 0.1, width: 0.6, height: 0.1), engineSequence: 0)] : [],
            rasterSize: .init(width: 400, height: 300), sourceOrientation: .up)
    }
    static func create(_ definition: OCRJobDefinition) throws -> OCRJobSnapshot {
        try OCRPreparation.apply(.create(definition, revision: .fresh()), current: nil).snapshot
    }
    static func edit(_ current: OCRJobSnapshot, _ edit: OCRJobEdit) throws -> OCRJobSnapshot {
        try OCRPreparation.apply(.edit(.init(reference: current.definition.reference, expectedRevision: current.revision,
            newRevision: .fresh(), edit: edit)), current: current).snapshot
    }
}
