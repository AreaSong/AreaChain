import CoreGraphics
import Foundation
import ImageIO
import Vision

struct CoreOCRVisionConfiguration: Equatable, Sendable {
    var languages = ["zh-Hans", "en-US"]
    var revision = VNRecognizeTextRequestRevision3
    var languageCorrection = true
    var automaticLanguageDetection = false
    var minimumTextHeight: Float = 0
}

struct CoreOCRVisionCapabilities: Equatable, Sendable {
    let engine = "com.apple.Vision.VNRecognizeTextRequest"
    let revision: Int
    let recognitionLevel = "accurate"
    let supportedLanguages: [String]
    var supportedRevisions: [Int] { Array(VNRecognizeTextRequest.supportedRevisions) }
}

/// 这里保留Vision原观察次序及归一化左下坐标，不伪称已经还原自然阅读顺序。
struct CoreOCRVisionLine: Equatable, Sendable {
    let observationIndex: Int
    let text: String
    let confidence: Float
    let bounds: CGRect
}

struct CoreOCRVisionOutput: Equatable, Sendable {
    let capabilities: CoreOCRVisionCapabilities
    let configuration: CoreOCRVisionConfiguration
    let lines: [CoreOCRVisionLine]
    var text: String { lines.map(\.text).joined(separator: "\n") }
}

enum CoreOCRVisionError: Error, Equatable {
    case unsupportedRevision, unsupportedLanguage(String), invalidConfiguration
}

/// 显式取消既阻止结果发布，也转发给当前Vision请求；取消从不生成空白成功。
final class CoreOCRCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var request: VNRequest?
    func cancel() {
        lock.lock(); cancelled = true; let current = request; lock.unlock()
        current?.cancel()
    }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func check() throws {
        lock.lock(); let value = cancelled; lock.unlock()
        if value { throw CancellationError() }
        try Task.checkCancellation()
    }
    func install(_ value: VNRequest?) throws {
        lock.lock(); request = value; let stop = cancelled; lock.unlock()
        if stop { value?.cancel(); throw CancellationError() }
    }
}

/// 本机真实Vision适配；输入仅为已取得的页像素，识别文字永远是数据。
struct CoreOCRVisionRecognizer: Sendable {
    func capabilities(_ configuration: CoreOCRVisionConfiguration = .init()) throws -> CoreOCRVisionCapabilities {
        let request = try configuredRequest(configuration)
        return .init(revision: request.revision, supportedLanguages: try request.supportedRecognitionLanguages())
    }

    func recognize(_ image: CGImage, configuration: CoreOCRVisionConfiguration = .init(),
                   cancellation: CoreOCRCancellation = .init()) throws -> CoreOCRVisionOutput {
        try cancellation.check()
        let request = try configuredRequest(configuration)
        let capabilities = CoreOCRVisionCapabilities(revision: request.revision,
            supportedLanguages: try request.supportedRecognitionLanguages())
        for language in configuration.languages where !capabilities.supportedLanguages.contains(language) {
            throw CoreOCRVisionError.unsupportedLanguage(language)
        }
        try cancellation.install(request)
        defer { try? cancellation.install(nil) }
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        try cancellation.check()
        let lines = (request.results ?? []).enumerated().compactMap { index, observation -> CoreOCRVisionLine? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return .init(observationIndex: index, text: candidate.string, confidence: candidate.confidence, bounds: observation.boundingBox)
        }
        return .init(capabilities: capabilities, configuration: configuration, lines: lines)
    }

    private func configuredRequest(_ configuration: CoreOCRVisionConfiguration) throws -> VNRecognizeTextRequest {
        guard VNRecognizeTextRequest.supportedRevisions.contains(configuration.revision) else { throw CoreOCRVisionError.unsupportedRevision }
        guard !configuration.languages.isEmpty, Set(configuration.languages).count == configuration.languages.count,
              configuration.minimumTextHeight.isFinite, (0...1).contains(configuration.minimumTextHeight),
              !configuration.automaticLanguageDetection || configuration.revision >= 3 else { throw CoreOCRVisionError.invalidConfiguration }
        let request = VNRecognizeTextRequest()
        request.revision = configuration.revision; request.recognitionLevel = .accurate
        request.recognitionLanguages = configuration.languages; request.usesLanguageCorrection = configuration.languageCorrection
        request.automaticallyDetectsLanguage = configuration.automaticLanguageDetection
        request.minimumTextHeight = configuration.minimumTextHeight
        return request
    }
}
