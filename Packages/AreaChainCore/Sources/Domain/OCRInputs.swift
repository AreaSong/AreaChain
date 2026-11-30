import CoreContracts
import Foundation

public enum OCRValidation: Error, Equatable, Sendable {
    case invalidInput, invalidResult, outOfOrder, stopped, alreadyCompleted, duplicateAttempt, missingJob, staleRevision, invalidTarget
}
public struct OCRJobRef: Hashable, Sendable {
    public let library: LibraryID
    public let invocation: InvocationID
    public init(library: LibraryID, invocation: InvocationID) { self.library = library; self.invocation = invocation }
}
public enum OCROrientation: Int, Sendable { case up = 1, upMirrored, down, downMirrored, leftMirrored, right, rightMirrored, left }
public enum OCRRecognitionMode: String, Sendable { case accurate, fast }
public struct OCRVisionOptions: Equatable, Sendable {
    public let languageCorrection: Bool
    public let automaticLanguageDetection: Bool
    public let minimumTextHeight: Double
    public init(languageCorrection: Bool = true, automaticLanguageDetection: Bool = false, minimumTextHeight: Double = 0) {
        self.languageCorrection = languageCorrection; self.automaticLanguageDetection = automaticLanguageDetection
        self.minimumTextHeight = minimumTextHeight
    }
}
public struct OCRRasterOptions: Equatable, Sendable {
    public let maximumDimension: Int
    public let pdfDPI: Double
    public let maximumPixelCount: Int
    public init(maximumDimension: Int = 12000, pdfDPI: Double = 300, maximumPixelCount: Int = 24_000_000) {
        self.maximumDimension = maximumDimension; self.pdfDPI = pdfDPI; self.maximumPixelCount = maximumPixelCount
    }
}
public struct OCRRasterSize: Equatable, Sendable {
    public let width: Int, height: Int
    public init(width: Int, height: Int) throws {
        guard width > 0, height > 0 else { throw OCRValidation.invalidResult }; self.width = width; self.height = height
    }
}
public struct OCRNormalizedRect: Equatable, Sendable {
    public let x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) throws {
        guard [x, y, width, height].allSatisfy(\.isFinite), x >= 0, y >= 0, width > 0, height > 0,
              x + width <= 1, y + height <= 1 else { throw OCRValidation.invalidInput }
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}
public struct OCRInputPage: Equatable, Sendable {
    public let source: ContentVersionRef
    public let page: Int
    public let orientation: OCROrientation
    public let region: OCRNormalizedRect?
    public let sourceLifecycleRevision: ObjectRevision?
    public init(source: ContentVersionRef, page: Int = 1, orientation: OCROrientation = .up, region: OCRNormalizedRect? = nil,
                sourceLifecycleRevision: ObjectRevision? = nil) throws {
        guard page > 0 else { throw OCRValidation.invalidInput }
        self.source = source; self.page = page; self.orientation = orientation; self.region = region
        self.sourceLifecycleRevision = sourceLifecycleRevision
    }
}
public struct OCRConfiguration: Equatable, Sendable {
    public let engineIdentifier: String
    public let engineRevision: Int
    public let languages: [String]
    public let mode: OCRRecognitionMode
    public let vision: OCRVisionOptions
    public let raster: OCRRasterOptions
    public init(engineIdentifier: String, engineRevision: Int, languages: [String], mode: OCRRecognitionMode = .accurate,
                vision: OCRVisionOptions = .init(), raster: OCRRasterOptions = .init()) throws {
        guard !engineIdentifier.isEmpty, engineRevision > 0, !languages.isEmpty,
              languages.allSatisfy({ !$0.isEmpty }), Set(languages).count == languages.count,
              vision.minimumTextHeight.isFinite, (0...1).contains(vision.minimumTextHeight), raster.maximumDimension > 0,
              raster.pdfDPI.isFinite, raster.pdfDPI > 0, raster.maximumPixelCount > 0 else { throw OCRValidation.invalidInput }
        self.engineIdentifier = engineIdentifier; self.engineRevision = engineRevision; self.languages = languages; self.mode = mode
        self.vision = vision; self.raster = raster
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.engineIdentifier.utf8.elementsEqual(rhs.engineIdentifier.utf8) && lhs.engineRevision == rhs.engineRevision &&
            lhs.mode == rhs.mode && lhs.vision == rhs.vision && lhs.raster == rhs.raster && lhs.languages.count == rhs.languages.count &&
            zip(lhs.languages, rhs.languages).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
    }
}
public struct OCRJobDefinition: Equatable, Sendable {
    public let reference: OCRJobRef
    public let pages: [OCRInputPage]
    public let configuration: OCRConfiguration
    public let createdAt: Instant
    public init(reference: OCRJobRef, pages: [OCRInputPage], configuration: OCRConfiguration, createdAt: Instant) throws {
        guard !pages.isEmpty, pages.allSatisfy({ $0.source.object.library == reference.library }) else { throw OCRValidation.invalidInput }
        for index in pages.indices where pages[..<index].contains(pages[index]) { throw OCRValidation.invalidInput }
        self.reference = reference; self.pages = pages; self.configuration = configuration; self.createdAt = createdAt
    }
}
