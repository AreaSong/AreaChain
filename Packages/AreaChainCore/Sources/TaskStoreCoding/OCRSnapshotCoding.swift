import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum OCRSnapshotCoding {
    package static func encode(_ value: OCRJobSnapshot) throws -> Data { try canonical(StoredOCRSnapshot(value)) }
    package static func encode(_ value: LocalOCRRequest) throws -> Data { try canonical(StoredOCRRequest(value)) }
    package static func snapshot(from data: Data) throws -> OCRJobSnapshot {
        let value = try StoreCoding.decode(StoredOCRSnapshot.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    package static func request(from data: Data) throws -> LocalOCRRequest {
        let value = try StoreCoding.decode(StoredOCRRequest.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
    private static func canonical<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return try encoder.encode(value)
    }
}
private struct StoredOCRInput: Codable {
    let library: String, object: String, revision: String
    let page: Int, orientation: Int
    let region: [Double]?
    let sourceLifecycle: String?
    init(_ value: OCRInputPage) {
        library = value.source.object.library.rawValue.uuidString; object = value.source.object.object.rawValue.uuidString
        revision = value.source.contentRevision.rawValue.uuidString; page = value.page; orientation = value.orientation.rawValue
        region = value.region.map { [$0.x, $0.y, $0.width, $0.height] }
        sourceLifecycle = value.sourceLifecycleRevision?.rawValue.uuidString
    }
    func value() throws -> OCRInputPage {
        guard let orientation = OCROrientation(rawValue: orientation) else { throw OCRValidation.invalidInput }
        return try .init(source: .init(object: StoreCoding.object(library: library, object: object),
            contentRevision: .init(rawValue: StoreCoding.uuid(revision))), page: page, orientation: orientation, region: rect(region),
            sourceLifecycleRevision: sourceLifecycle.map { .init(rawValue: try StoreCoding.uuid($0)) })
    }
}
private func rect(_ values: [Double]?) throws -> OCRNormalizedRect? {
    guard let values else { return nil }; guard values.count == 4 else { throw OCRValidation.invalidInput }
    return try .init(x: values[0], y: values[1], width: values[2], height: values[3])
}
private struct StoredOCRConfig: Codable {
    let engine: String, mode: String
    let revision: Int, languages: [String]
    let correction: Bool, automatic: Bool
    let minimumHeight: Double, dpi: Double
    let dimension: Int, pixels: Int
    init(_ value: OCRConfiguration) {
        engine = value.engineIdentifier; mode = value.mode.rawValue; revision = value.engineRevision; languages = value.languages
        correction = value.vision.languageCorrection; automatic = value.vision.automaticLanguageDetection
        minimumHeight = value.vision.minimumTextHeight; dpi = value.raster.pdfDPI
        dimension = value.raster.maximumDimension; pixels = value.raster.maximumPixelCount
    }
    func value() throws -> OCRConfiguration {
        guard let mode = OCRRecognitionMode(rawValue: mode) else { throw OCRValidation.invalidInput }
        return try .init(engineIdentifier: engine, engineRevision: revision, languages: languages, mode: mode,
            vision: .init(languageCorrection: correction, automaticLanguageDetection: automatic, minimumTextHeight: minimumHeight),
            raster: .init(maximumDimension: dimension, pdfDPI: dpi, maximumPixelCount: pixels))
    }
}
private struct StoredOCRDefinition: Codable {
    let library: String, invocation: String
    let pages: [StoredOCRInput]
    let configuration: StoredOCRConfig
    let created: Double
    init(_ value: OCRJobDefinition) {
        library = value.reference.library.rawValue.uuidString; invocation = value.reference.invocation.rawValue.uuidString
        pages = value.pages.map(StoredOCRInput.init); configuration = StoredOCRConfig(value.configuration)
        created = value.createdAt.value.timeIntervalSinceReferenceDate
    }
    func value() throws -> OCRJobDefinition {
        try .init(reference: .init(library: .init(rawValue: StoreCoding.uuid(library)), invocation: .init(rawValue: StoreCoding.uuid(invocation))),
            pages: pages.map { try $0.value() }, configuration: configuration.value(), createdAt: Instant(Date(timeIntervalSinceReferenceDate: created)))
    }
}
private struct StoredOCRObservation: Codable {
    let text: String
    let confidence: Double?
    let bounds: [Double]?
    let readingOrder: Int?, sequence: Int
    init(_ value: OCRTextObservation) {
        text = value.text; confidence = value.confidence; bounds = value.bounds.map { [$0.x, $0.y, $0.width, $0.height] }
        readingOrder = value.readingOrder; sequence = value.engineSequence
    }
    func value() throws -> OCRTextObservation {
        try .init(text: text, confidence: confidence, bounds: rect(bounds), readingOrder: readingOrder, engineSequence: sequence)
    }
}
private struct StoredOCRResult: Codable {
    let input: StoredOCRInput
    let config: StoredOCRConfig
    let attempt: String, state: String
    let observations: [StoredOCRObservation]
    let size: [Int]?, orientation: Int?
    init(_ value: OCRPageResult) {
        input = StoredOCRInput(value.input); config = StoredOCRConfig(value.configuration); attempt = value.attempt.uuidString
        switch value.state {
        case .recognized: state = "recognized"
        case .noText: state = "noText"
        case .failed(let failure): state = failure.rawValue
        }
        observations = value.observations.map(StoredOCRObservation.init); size = value.rasterSize.map { [$0.width, $0.height] }
        orientation = value.sourceOrientation?.rawValue
    }
    func value() throws -> OCRPageResult {
        let state: OCRPageResultState
        if self.state == "recognized" { state = .recognized } else if self.state == "noText" { state = .noText }
        else if let failure = OCRPageFailure(rawValue: self.state) { state = .failed(failure) } else { throw OCRValidation.invalidResult }
        var raster: OCRRasterSize?, direction: OCROrientation?
        if let size { guard size.count == 2 else { throw OCRValidation.invalidResult }; raster = try .init(width: size[0], height: size[1]) }
        if let orientation { guard let value = OCROrientation(rawValue: orientation) else { throw OCRValidation.invalidResult }; direction = value }
        return try .init(input: input.value(), configuration: config.value(), attempt: StoreCoding.uuid(attempt), state: state,
            observations: observations.map { try $0.value() }, rasterSize: raster, sourceOrientation: direction)
    }
}
private struct StoredOCRPage: Codable {
    let input: StoredOCRInput
    let attempts: [StoredOCRResult]
    let edited: String?
    init(_ value: OCRPageSnapshot) { input = StoredOCRInput(value.input); attempts = value.attempts.map(StoredOCRResult.init); edited = value.editedText }
    func value() throws -> OCRPageSnapshot { try .init(input: input.value(), attempts: attempts.map { try $0.value() }, editedText: edited) }
}
private enum StoredOCRTarget: Codable {
    case task(Data), record(Data), taskDescription(Data)
    init(_ value: OCRTargetRequest) throws {
        switch value {
        case .task(let request): self = .task(try TaskAggregateCoding.encode(request))
        case .record(let request): self = .record(try RecordSnapshotCoding.encode(request))
        case .taskDescription(let append): self = .taskDescription(try TaskDefinitionCoding.encode(append.request))
        }
    }
    func value() throws -> OCRTargetRequest {
        switch self {
        case .task(let data): try .task(TaskAggregateCoding.request(from: data))
        case .record(let data): try .record(RecordSnapshotCoding.request(from: data))
        case .taskDescription(let data): try .taskDescription(.init(request: TaskDefinitionCoding.request(from: data)))
        }
    }
}
private struct StoredOCRSnapshot: Codable {
    let definition: StoredOCRDefinition
    let revision: String
    let pages: [StoredOCRPage]
    let stopped: Bool
    let bindings: [StoredOCRBinding]
    init(_ value: OCRJobSnapshot) throws {
        definition = StoredOCRDefinition(value.definition); revision = value.revision.rawValue.uuidString; pages = value.pages.map(StoredOCRPage.init)
        stopped = value.isStopped; bindings = try value.bindings.map(StoredOCRBinding.init)
    }
    func value() throws -> OCRJobSnapshot {
        try .init(definition: definition.value(), revision: .init(rawValue: StoreCoding.uuid(revision)),
            pages: pages.map { try $0.value() }, isStopped: stopped, bindings: bindings.map { try $0.value() })
    }
}
private struct StoredOCRBinding: Codable {
    let source: String
    let request: StoredOCRTarget
    init(_ value: OCRTargetBinding) throws { source = value.sourceRevision.rawValue.uuidString; request = try StoredOCRTarget(value.request) }
    func value() throws -> OCRTargetBinding { try .init(sourceRevision: .init(rawValue: StoreCoding.uuid(source)), request: request.value()) }
}
private enum StoredOCREdit: Codable {
    case recordPage(Int, StoredOCRResult), revisePage(Int, String), resume, bindTarget(StoredOCRTarget)
    init(_ value: OCRJobEdit) throws {
        switch value {
        case .recordPage(let ordinal, let result): self = .recordPage(ordinal, StoredOCRResult(result))
        case .revisePage(let ordinal, let text): self = .revisePage(ordinal, text)
        case .resume: self = .resume
        case .bindTarget(let target): self = .bindTarget(try StoredOCRTarget(target))
        }
    }
    func value() throws -> OCRJobEdit {
        switch self {
        case .recordPage(let ordinal, let result): return try .recordPage(ordinal: ordinal, result: result.value())
        case .revisePage(let ordinal, let text): return .revisePage(ordinal: ordinal, text: text)
        case .resume: return .resume
        case .bindTarget(let target): return try .bindTarget(target.value())
        }
    }
}
private enum StoredOCRMutation: Codable {
    case create(StoredOCRDefinition, String), edit(String, String, String, String, StoredOCREdit)
    init(_ value: LocalOCRMutation) throws {
        switch value {
        case .create(let definition, let revision): self = .create(StoredOCRDefinition(definition), revision.rawValue.uuidString)
        case .edit(let change): self = .edit(change.reference.library.rawValue.uuidString, change.reference.invocation.rawValue.uuidString,
            change.expectedRevision.rawValue.uuidString, change.newRevision.rawValue.uuidString, try StoredOCREdit(change.edit))
        }
    }
    func value() throws -> LocalOCRMutation {
        switch self {
        case .create(let definition, let revision): return try .create(definition.value(), revision: .init(rawValue: StoreCoding.uuid(revision)))
        case .edit(let library, let invocation, let expected, let new, let edit):
            return try .edit(.init(reference: .init(library: .init(rawValue: StoreCoding.uuid(library)),
                invocation: .init(rawValue: StoreCoding.uuid(invocation))), expectedRevision: .init(rawValue: StoreCoding.uuid(expected)),
                newRevision: .init(rawValue: StoreCoding.uuid(new)), edit: edit.value()))
        }
    }
}
private struct StoredOCRRequest: Codable {
    let library: String, invocation: String, request: String
    let mutation: StoredOCRMutation
    init(_ value: LocalOCRRequest) throws {
        library = value.reference.library.rawValue.uuidString; invocation = value.reference.invocation.rawValue.uuidString
        request = value.reference.request.rawValue.uuidString; mutation = try StoredOCRMutation(value.mutation)
    }
    func value() throws -> LocalOCRRequest {
        try .init(reference: .init(library: .init(rawValue: StoreCoding.uuid(library)), invocation: .init(rawValue: StoreCoding.uuid(invocation)),
            request: .init(rawValue: StoreCoding.uuid(request))), mutation: mutation.value())
    }
}
