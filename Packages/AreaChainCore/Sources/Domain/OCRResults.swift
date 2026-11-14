import CoreContracts
import Foundation

public enum OCRPageFailure: String, Sendable {
    case unsupportedLanguage, unsupportedFormat, protectedContent, missingSource, invalidPage, budget, cancelled, recognitionFailed, sourceChanged
}
public enum OCRPageResultState: Equatable, Sendable { case recognized, noText, failed(OCRPageFailure) }
public struct OCRTextObservation: Equatable, Sendable {
    public let text: String
    public let confidence: Double?
    /// 方向处理后的图像归一化坐标，左下为原点；无可靠位置时保留nil。
    public let bounds: OCRNormalizedRect?
    public let readingOrder: Int?
    public let engineSequence: Int
    public init(text: String, confidence: Double? = nil, bounds: OCRNormalizedRect? = nil, readingOrder: Int? = nil,
                engineSequence: Int = 0) throws {
        guard !text.isEmpty, confidence.map({ $0.isFinite && (0...1).contains($0) }) ?? true,
              readingOrder.map({ $0 >= 0 }) ?? true, engineSequence >= 0 else { throw OCRValidation.invalidResult }
        self.text = text; self.confidence = confidence; self.bounds = bounds; self.readingOrder = readingOrder
        self.engineSequence = engineSequence
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text.utf8.elementsEqual(rhs.text.utf8) && lhs.confidence == rhs.confidence && lhs.bounds == rhs.bounds &&
            lhs.readingOrder == rhs.readingOrder && lhs.engineSequence == rhs.engineSequence
    }
}
public struct OCRPageResult: Equatable, Sendable {
    public let input: OCRInputPage
    public let configuration: OCRConfiguration
    public let attempt: UUID
    public let state: OCRPageResultState
    public let observations: [OCRTextObservation]
    public let rasterSize: OCRRasterSize?
    public let sourceOrientation: OCROrientation?
    public init(input: OCRInputPage, configuration: OCRConfiguration, attempt: UUID, state: OCRPageResultState,
                observations: [OCRTextObservation], rasterSize: OCRRasterSize? = nil, sourceOrientation: OCROrientation? = nil) throws {
        switch state {
        case .recognized: guard !observations.isEmpty else { throw OCRValidation.invalidResult }
        case .noText, .failed: guard observations.isEmpty else { throw OCRValidation.invalidResult }
        }
        let order = observations.compactMap(\.readingOrder)
        guard Set(order).count == order.count, Set(observations.map(\.engineSequence)).count == observations.count else {
            throw OCRValidation.invalidResult
        }
        if let rasterSize {
            guard rasterSize.width <= configuration.raster.maximumDimension, rasterSize.height <= configuration.raster.maximumDimension,
                  rasterSize.height <= configuration.raster.maximumPixelCount / rasterSize.width else {
                throw OCRValidation.invalidResult
            }
        }
        self.input = input; self.configuration = configuration; self.attempt = attempt; self.state = state; self.observations = observations
        self.rasterSize = rasterSize
        self.sourceOrientation = sourceOrientation
    }
    public var isSuccess: Bool {
        switch state {
        case .recognized, .noText: true
        case .failed: false
        }
    }
    public var text: String { observations.map(\.text).joined(separator: "\n") }
}
public struct OCRPageSnapshot: Equatable, Sendable {
    public let input: OCRInputPage
    public let attempts: [OCRPageResult]
    public let editedText: String?
    public init(input: OCRInputPage, attempts: [OCRPageResult], editedText: String? = nil) throws {
        guard attempts.allSatisfy({ $0.input == input }), Set(attempts.map(\.attempt)).count == attempts.count,
              !attempts.dropLast().contains(where: \.isSuccess), editedText == nil || attempts.last?.isSuccess == true else {
            throw OCRValidation.invalidResult
        }
        self.input = input; self.attempts = attempts; self.editedText = editedText
    }
    public var result: OCRPageResult? { attempts.last }
    public var text: String? { editedText ?? result.flatMap { $0.isSuccess ? $0.text : nil } }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.input == rhs.input && lhs.attempts == rhs.attempts && DocumentText.equal(lhs.editedText, rhs.editedText)
    }
}
