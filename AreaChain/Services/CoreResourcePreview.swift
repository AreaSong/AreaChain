import ApplicationCore
import CoreGraphics
import CoreContracts
import CryptoKit
import Domain
import Foundation
import ImageIO

/// Data-only预览没有URL加载/外部执行路径，PDF只栅格化指定页，不提取或索引正文。
enum CoreResourceVisual: Sendable {
    case image(CGImage)
    case pdf(CGImage, page: Int, count: Int)
    case text(String)
    case metadataOnly
}

enum CoreResourcePreviewError: Error { case corrupt, protectedPDF, invalidPage }

struct CoreResourcePreviewDecoder: Sendable {
    var maximumDimension = 2048
    var maximumTextBytes = 1024 * 1024

    func decode(_ read: ResourceRead, page: Int = 1) throws -> CoreResourceVisual {
        guard read.snapshot.metadata.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
        guard read.content.reference.object == read.snapshot.metadata.reference.object else { throw CoreResourcePreviewError.corrupt }
        guard let bytes = read.bytes else {
            guard read.content.byteCount > ResourceStageInput.maximumInlineByteCount else { throw CoreResourcePreviewError.corrupt }
            return .metadataOnly
        }
        guard read.content.byteCount == bytes.count,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == read.content.digest else {
            throw CoreResourcePreviewError.corrupt
        }
        try Task.checkCancellation()
        if let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider) {
            return try pdf(document, page: page)
        }
        if bytes.starts(with: Data("%PDF-".utf8)) || read.content.mediaType == "application/pdf" {
            throw CoreResourcePreviewError.corrupt
        }
        if let source = CGImageSourceCreateWithData(bytes as CFData, nil), CGImageSourceGetCount(source) > 0 {
            _ = try CoreResourceImageDecoder.header(from: source, reference: read.content.reference)
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumDimension, kCGImageSourceShouldCacheImmediately: true]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw CoreResourcePreviewError.corrupt
            }
            return .image(image)
        }
        if read.content.mediaType.hasPrefix("image/") { throw CoreResourcePreviewError.corrupt }
        if bytes.count <= maximumTextBytes, let text = String(data: bytes, encoding: .utf8),
           text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) || [UInt32(10), 13, 9].contains($0.value) }) {
            return .text(text)
        }
        return .metadataOnly
    }

    func imageMetadata(_ read: ResourceRead) throws -> CoreResourceImageHeader? {
        guard read.snapshot.metadata.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
        guard read.content.reference.object == read.snapshot.metadata.reference.object else { throw CoreResourcePreviewError.corrupt }
        guard let bytes = read.bytes else {
            guard read.content.byteCount > ResourceStageInput.maximumInlineByteCount else { throw CoreResourcePreviewError.corrupt }
            return nil
        }
        guard read.content.byteCount == bytes.count,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == read.content.digest else { throw CoreResourcePreviewError.corrupt }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        return try CoreResourceImageDecoder.header(from: source, reference: read.content.reference)
    }

    private func pdf(_ document: CGPDFDocument, page number: Int) throws -> CoreResourceVisual {
        guard !document.isEncrypted else { throw CoreResourcePreviewError.protectedPDF }
        guard number > 0, number <= document.numberOfPages, let page = document.page(at: number) else {
            throw CoreResourcePreviewError.invalidPage
        }
        let box = page.getBoxRect(.cropBox)
        guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else { throw CoreResourcePreviewError.corrupt }
        let scale = min(CGFloat(maximumDimension) / max(box.width, box.height), 1)
        let width = max(1, Int(ceil(box.width * scale))), height = max(1, Int(ceil(box.height * scale)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CoreResourcePreviewError.corrupt
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: width, height: height), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw CoreResourcePreviewError.corrupt }
        return .pdf(image, page: number, count: document.numberOfPages)
    }
}
