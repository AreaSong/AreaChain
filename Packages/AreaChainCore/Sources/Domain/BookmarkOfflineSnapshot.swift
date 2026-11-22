import CoreContracts
import Foundation

public enum BookmarkOfflineError: Error, Equatable, Sendable {
    case invalidSnapshot, noReadableBody, unsupportedResponse, budgetExceeded
    case invalidRequest, staleBookmark, missingPreparation, unavailableImage
}

public enum BookmarkImageOmission: String, Error, Sendable {
    case unsupportedAddress, deniedAddress, tooLarge, unsupportedFormat, unavailable, budget, missingSource
}

public struct BookmarkOfflineImage: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case retained(ContentVersionRef)
        case omitted(BookmarkImageOmission)
    }

    public let block: BodyBlockID
    public let source: String?
    public let finalURL: String?
    public let alt: String
    public let outcome: Outcome

    public init(block: BodyBlockID, source: String?, finalURL: String?, alt: String, outcome: Outcome) {
        self.block = block
        self.source = source
        self.finalURL = finalURL
        self.alt = alt
        self.outcome = outcome
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.block == rhs.block && lhs.outcome == rhs.outcome && DocumentText.equal(lhs.source, rhs.source) &&
            DocumentText.equal(lhs.finalURL, rhs.finalURL) && DocumentText.equal(lhs.alt, rhs.alt)
    }
}

/// 离线内容沿收藏对象身份追加，手工元数据由独立的对象修订管理。
public struct BookmarkOfflineSnapshot: Equatable, Sendable {
    public static let retainedImageLimit = 20
    public static let imagePositionLimit = 512

    public let source: ObjectRevisionRef
    public let originalURL: String
    public let finalURL: String
    public let capturedAt: Instant
    public let document: ContentDocument
    public let images: [BookmarkOfflineImage]
    public let omittedInteractiveContent: Bool

    public var version: ContentVersionRef { document.version }
    public var isPartial: Bool {
        omittedInteractiveContent || images.contains { if case .omitted = $0.outcome { true } else { false } }
    }

    public init(source: ObjectRevisionRef, originalURL: String, finalURL: String, capturedAt: Instant,
                document: ContentDocument, images: [BookmarkOfflineImage], omittedInteractiveContent: Bool) throws {
        guard images.count <= Self.imagePositionLimit, document.owner == .init(object: source.object, kind: .bookmarkOffline),
              BookmarkSnapshot.isWebAddress(originalURL), BookmarkSnapshot.isWebAddress(finalURL),
              Set(images.map(\.block)).count == images.count else { throw BookmarkOfflineError.invalidSnapshot }
        try Self.validateBody(document, images: images)
        self.source = source
        self.originalURL = originalURL
        self.finalURL = finalURL
        self.capturedAt = capturedAt
        self.document = document
        self.images = images
        self.omittedInteractiveContent = omittedInteractiveContent
    }

    private static func validateBody(_ document: ContentDocument, images: [BookmarkOfflineImage]) throws {
        let mapping = Dictionary(uniqueKeysWithValues: images.map { ($0.block, $0) })
        var visited: [BodyBlockID] = []
        var retained = Set<ContentVersionRef>()
        var hasBody = false
        for block in document.blocks {
            if let image = mapping[block.id] {
                try validateImage(image, block: block)
                if case .retained(let reference) = image.outcome {
                    guard retained.insert(reference).inserted, retained.count <= retainedImageLimit else {
                        throw BookmarkOfflineError.invalidSnapshot
                    }
                }
                visited.append(block.id)
            } else {
                guard case .reference = block.content else {
                    if let text = block.literalText, Self.hasText(text) { hasBody = true }
                    if case .table(let table) = block.content,
                       table.rows.contains(where: { $0.cells.contains { Self.hasText($0.text) } }) { hasBody = true }
                    continue
                }
                throw BookmarkOfflineError.invalidSnapshot
            }
        }
        guard visited == images.map(\.block) else { throw BookmarkOfflineError.invalidSnapshot }
        guard hasBody else { throw BookmarkOfflineError.noReadableBody }
    }

    private static func hasText(_ value: String) -> Bool { !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private static func validateImage(_ image: BookmarkOfflineImage, block: ContentBlock) throws {
        if let finalURL = image.finalURL, !BookmarkSnapshot.isWebAddress(finalURL) { throw BookmarkOfflineError.invalidSnapshot }
        switch image.outcome {
        case .retained(let ref):
            guard let source = image.source, BookmarkSnapshot.isWebAddress(source), image.finalURL != nil,
                  case .reference(.resource, let relation) = block.content, relation.target == .fixed(ref) else {
                throw BookmarkOfflineError.invalidSnapshot
            }
        case .omitted:
            guard case .paragraph(let placeholder) = block.content, placeholder.isEmpty else { throw BookmarkOfflineError.invalidSnapshot }
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source && lhs.document == rhs.document && lhs.capturedAt == rhs.capturedAt &&
            DocumentText.equal(lhs.originalURL, rhs.originalURL) && DocumentText.equal(lhs.finalURL, rhs.finalURL) &&
            lhs.images == rhs.images && lhs.omittedInteractiveContent == rhs.omittedInteractiveContent
    }
}
