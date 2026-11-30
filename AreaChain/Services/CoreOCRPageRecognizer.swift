import ApplicationCore
import CoreGraphics
import Domain
import Foundation

/// 真产品入口只从受管fixed版本端口取字节，不接来源路径，也不把接口值当授权。
struct CoreOCRPageRecognizer: Sendable {
    let resources: any ResourcePersistencePort

    func recognize(_ input: OCRInputPage, configuration: OCRConfiguration, attempt: UUID,
                   cancellation: CoreOCRCancellation) throws -> OCRPageResult {
        do {
            guard configuration.engineIdentifier == "com.apple.Vision.VNRecognizeTextRequest", configuration.mode == .accurate,
                  input.orientation == .up, input.region == nil else { throw CoreOCRVisionError.invalidConfiguration }
            try cancellation.check()
            let witness = ResourceLifecycleWitness(object: input.source.object, revision: input.sourceLifecycleRevision)
            try resources.requireActiveLifecycle(witness)
            let read = try resources.openResourceVersion(input.source)
            try resources.requireActiveLifecycle(witness)
            guard read.content.reference == input.source else { throw CoreOCRRasterError.invalidSource }
            let budget = CoreOCRRasterBudget(pdfDPI: configuration.raster.pdfDPI,
                maximumPixels: configuration.raster.maximumPixelCount, maximumDimension: configuration.raster.maximumDimension)
            let raster = try CoreOCRRasterizer().page(content: read.content, source: read.source, number: input.page,
                budget: budget, cancellation: cancellation)
            let options = CoreOCRVisionConfiguration(languages: configuration.languages, revision: configuration.engineRevision,
                languageCorrection: configuration.vision.languageCorrection,
                automaticLanguageDetection: configuration.vision.automaticLanguageDetection,
                minimumTextHeight: Float(configuration.vision.minimumTextHeight))
            let output = try CoreOCRVisionRecognizer().recognize(raster.image, configuration: options, cancellation: cancellation)
            try raster.validateSource()
            try resources.requireActiveLifecycle(witness)
            try cancellation.check()
            let observations = try output.lines.map { line in
                try OCRTextObservation(text: line.text, confidence: Double(line.confidence),
                    bounds: .init(x: line.bounds.minX, y: line.bounds.minY, width: line.bounds.width, height: line.bounds.height),
                    readingOrder: nil, engineSequence: line.observationIndex)
            }
            return try .init(input: input, configuration: configuration, attempt: attempt,
                state: observations.isEmpty ? .noText : .recognized, observations: observations,
                rasterSize: .init(width: raster.image.width, height: raster.image.height),
                sourceOrientation: OCROrientation(rawValue: Int(raster.originalOrientation)))
        } catch {
            let failure: OCRPageFailure = cancellation.isCancelled || Task.isCancelled ? .cancelled : Self.failure(error)
            return try .init(input: input, configuration: configuration, attempt: attempt, state: .failed(failure), observations: [])
        }
    }

    static func failure(_ error: any Error) -> OCRPageFailure {
        switch error {
        case is CancellationError: .cancelled
        case CoreOCRVisionError.unsupportedLanguage: .unsupportedLanguage
        case CoreOCRRasterError.protectedPDF, ResourceValidation.unsupportedProtection: .protectedContent
        case CoreOCRRasterError.missingPage: .invalidPage
        case CoreOCRRasterError.invalidBudget, CoreOCRRasterError.pixelBudget: .budget
        case CoreOCRRasterError.invalidSource, ResourceValidation.corruptBytes: .sourceChanged
        case ResourceValidation.missingBytes, ResourceValidation.versionUnavailable, ResourceValidation.unavailableLifecycle: .missingSource
        case CoreOCRRasterError.unsupportedFormat, CoreOCRRasterError.multipleImageFrames: .unsupportedFormat
        default: .recognitionFailed
        }
    }
}
