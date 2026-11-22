import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation
import ImageIO

struct CoreBookmarkArchiveBuilder: Sendable {
    let client: CoreBookmarkHTTP
    let stageResource: @Sendable (ResourceStageInput) throws -> ResourceContentVersion
    let clock: @Sendable () -> Date

    func prepare(_ intent: BookmarkOfflineIntent, deadline: ContinuousClock.Instant) async throws -> BookmarkOfflinePreparation {
        let page = try await client.fetch(intent.source.url, limit: CoreBookmarkOfflineBudget.document, deadline: deadline)
        let time = try Instant(clock())
        try CoreBookmarkOfflineBudget.check(deadline)
        let extracted = try CoreBookmarkHTML.read(page)
        try CoreBookmarkOfflineBudget.check(deadline)
        var content: [ContentBlock] = [], images: [BookmarkOfflineImage] = [], assets: [LocalResourceRequest] = []
        var imageAllowance = CoreBookmarkOfflineBudget.totalImages, imageAttempts = 0
        for part in extracted.parts {
            try CoreBookmarkOfflineBudget.check(deadline)
            let block = BodyBlockID.fresh()
            switch part {
            case .text(let value): content.append(try .init(id: block, content: value))
            case .image(let source, let alt):
                let imageIntent = ImageIntent(block: block, rawURL: source, alt: alt, source: intent, observedAt: time, deadline: deadline)
                let cap = min(imageAllowance, CoreBookmarkOfflineBudget.image)
                let mayFetch = imageAttempts < CoreBookmarkOfflineBudget.imageCount && cap > 0
                if mayFetch { imageAttempts += 1; imageAllowance -= cap }
                let image = try await prepareImage(imageIntent, relativeTo: page.finalURL, limit: mayFetch ? cap : 0)
                imageAllowance += image.unusedAllowance
                content.append(image.block)
                images.append(image.manifest)
                if let asset = image.asset { assets.append(asset) }
            }
        }
        try CoreBookmarkOfflineBudget.check(deadline)
        let document = try ContentDocument(owner: .init(object: intent.source.reference.object, kind: .bookmarkOffline),
            revision: intent.version.contentRevision, blocks: content)
        let snapshot = try BookmarkOfflineSnapshot(source: intent.source.reference, originalURL: intent.source.url,
            finalURL: page.finalURL.absoluteString, capturedAt: time, document: document, images: images,
            omittedInteractiveContent: extracted.omittedInteractiveContent)
        return try .init(intent: intent, snapshot: snapshot, assets: assets)
    }

    private struct ImageIntent {
        let block: BodyBlockID
        let rawURL: String?
        let alt: String
        let source: BookmarkOfflineIntent
        let observedAt: Instant
        let deadline: ContinuousClock.Instant
    }

    private struct ImagePreparation {
        let manifest: BookmarkOfflineImage
        let block: ContentBlock
        let asset: LocalResourceRequest?
        let unusedAllowance: Int
    }

    private func prepareImage(_ image: ImageIntent, relativeTo base: URL, limit: Int) async throws -> ImagePreparation {
        guard let raw = image.rawURL else { return try omit(image, source: nil, reason: .missingSource, allowance: limit) }
        guard raw.utf8.count <= 8_192 else { return try omit(image, source: nil, reason: .tooLarge, allowance: limit) }
        guard let address = URL(string: raw, relativeTo: base)?.absoluteURL, BookmarkSnapshot.isWebAddress(address.absoluteString) else {
            return try omit(image, source: raw, reason: .unsupportedAddress, allowance: limit)
        }
        let source = address.absoluteString
        guard limit > 0 else { return try omit(image, source: source, reason: .budget, allowance: 0) }
        let fetched: CoreBookmarkFetched
        let imageDeadline = min(image.deadline, ContinuousClock().now.advanced(by: .seconds(5)))
        do { fetched = try await client.fetch(source, limit: limit, deadline: imageDeadline) }
        catch is CancellationError { throw CancellationError() }
        catch { return try omit(image, source: source, reason: Self.reason(error), allowance: 0) }
        // 失败的传输也消耗已分配额度，不能借无效图重复消耗整份预算。
        let allowance = limit - fetched.transferredBytes
        let format: RasterFormat
        do { format = try Self.raster(fetched) }
        catch let reason as BookmarkImageOmission {
            return try omit(image, source: source, finalURL: fetched.finalURL.absoluteString, reason: reason, allowance: allowance)
        }
        try CoreBookmarkOfflineBudget.check(image.deadline)
        let staged = try stage(fetched.bytes, format: format, image: image)
        let reference = staged.1
        let relation = try RelationRef(id: .fresh(), source: .init(owner: image.source.version.object, position: .block(image.block)),
            target: .fixed(reference))
        return try .init(manifest: .init(block: image.block, source: source, finalURL: fetched.finalURL.absoluteString, alt: image.alt,
            outcome: .retained(reference)), block: .init(id: image.block, content: .reference(kind: .resource, relation: relation)),
            asset: staged.0, unusedAllowance: allowance)
    }

    private func stage(_ data: Data, format: RasterFormat, image: ImageIntent) throws -> (LocalResourceRequest, ContentVersionRef) {
        let library = image.source.request.library
        let object = ObjectRef(library: library, object: .fresh())
        let version = ContentVersionRef(object: object, contentRevision: .fresh())
        let request = CommitRequestRef(library: library, invocation: image.source.request.invocation, request: .fresh())
        let filename = "image." + format.suffix
        let content = try stageResource(.init(request: request, version: version, filename: filename, mediaType: format.media, data: data))
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard content.reference == version, content.byteCount == data.count, content.mediaType == format.media,
              content.filename == filename, content.digest == digest, content.capture == nil else {
            throw BookmarkOfflineError.unavailableImage
        }
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: filename,
            createdAt: image.observedAt, modifiedAt: image.observedAt)
        let value = try ResourceSnapshot(metadata: metadata, content: content)
        return (.init(reference: request, mutation: .create(value)), version)
    }

    private func omit(_ image: ImageIntent, source: String?, finalURL: String? = nil,
                      reason: BookmarkImageOmission, allowance: Int) throws -> ImagePreparation {
        try .init(manifest: .init(block: image.block, source: source, finalURL: finalURL, alt: image.alt, outcome: .omitted(reason)),
            block: .init(id: image.block, content: .paragraph("")), asset: nil, unusedAllowance: allowance)
    }

    private static func reason(_ error: Error) -> BookmarkImageOmission {
        switch error {
        case CoreBookmarkFetchError.deniedAddress: .deniedAddress
        case CoreBookmarkFetchError.invalidAddress: .unsupportedAddress
        case CoreBookmarkFetchError.tooLarge: .tooLarge
        case CoreBookmarkFetchError.timedOut: .budget
        default: .unavailable
        }
    }

    private struct RasterFormat {
        let media: String
        let suffix: String
    }

    private static func raster(_ file: CoreBookmarkFetched) throws -> RasterFormat {
        guard let source = CGImageSourceCreateWithData(file.bytes as CFData, nil), CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source), let format = formats[type as String],
              file.mediaType.split(separator: ";").first?.lowercased() == format.media,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { throw BookmarkImageOmission.unsupportedFormat }
        guard w <= CoreBookmarkOfflineBudget.imagePixels / h else { throw BookmarkImageOmission.tooLarge }
        let thumbnail: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 128]
        guard CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary) != nil else { throw BookmarkImageOmission.unsupportedFormat }
        return format
    }

    private static let formats: [String: RasterFormat] = [
        "public.jpeg": .init(media: "image/jpeg", suffix: "jpg"), "public.png": .init(media: "image/png", suffix: "png"),
        "org.webmproject.webp": .init(media: "image/webp", suffix: "webp"), "com.compuserve.gif": .init(media: "image/gif", suffix: "gif")
    ]
}
