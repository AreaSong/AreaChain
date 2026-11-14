import ApplicationCore
import CoreContracts
import CoreGraphics
import CryptoKit
import Domain
import Foundation
import ImageIO

struct CoreOCRRasterBudget: Equatable, Sendable {
    static let supportedMaximumPixels = 24_000_000
    static let supportedMaximumDimension = 12_000
    var pdfDPI: Double = 300
    var maximumPixels = 24_000_000
    var maximumDimension = 12_000
}

struct CoreOCRRasterPage: @unchecked Sendable {
    let source: ContentVersionRef
    let page: Int
    let pageCount: Int
    let image: CGImage
    let originalOrientation: UInt32
    let pdfDPI: Double?
    var validateSource: @Sendable () throws -> Void = {}
}

enum CoreOCRRasterError: Error, Equatable {
    case invalidBudget, invalidSource, unsupportedFormat, multipleImageFrames, protectedPDF, missingPage, corrupt, pixelBudget
}

/// 调用方须先从普通受管fixed版本端口取得来源；source本身不代表访问授权。
struct CoreOCRRasterizer: Sendable {
    func page(content: ResourceContentVersion, source: any ResourceByteSource, number: Int,
              budget: CoreOCRRasterBudget = .init(), cancellation: CoreOCRCancellation = .init()) throws -> CoreOCRRasterPage {
        guard source.byteCount == content.byteCount else { throw CoreOCRRasterError.invalidSource }
        guard number > 0, budget.pdfDPI.isFinite, budget.pdfDPI > 0,
              budget.maximumPixels > 0, budget.maximumDimension > 0 else { throw CoreOCRRasterError.invalidBudget }
        guard budget.maximumPixels <= CoreOCRRasterBudget.supportedMaximumPixels,
              budget.maximumDimension <= CoreOCRRasterBudget.supportedMaximumDimension else { throw CoreOCRRasterError.pixelBudget }
        let context = CoreOCRDataProviderContext(source: source, cancellation: cancellation)
        try context.verifyDigest(content.digest)
        let provider = try context.provider()
        var result: CoreOCRRasterPage
        if content.mediaType == "application/pdf" {
            guard let document = CGPDFDocument(provider) else { try context.check(); throw CoreOCRRasterError.corrupt }
            result = try pdf(document, content: content, number: number, budget: budget)
        } else {
            guard number == 1 else { throw CoreOCRRasterError.missingPage }
            guard let imageSource = CGImageSourceCreateWithDataProvider(provider, nil) else {
                try context.check(); throw CoreOCRRasterError.unsupportedFormat
            }
            result = try image(imageSource, content: content, budget: budget)
        }
        try context.check()
        result.validateSource = { try context.check() }
        return result
    }

    func pageCount(content: ResourceContentVersion, source: any ResourceByteSource,
                   cancellation: CoreOCRCancellation) throws -> Int {
        guard source.byteCount == content.byteCount else { throw CoreOCRRasterError.invalidSource }
        let context = CoreOCRDataProviderContext(source: source, cancellation: cancellation)
        try context.verifyDigest(content.digest)
        let provider = try context.provider()
        let count: Int
        if content.mediaType == "application/pdf" {
            guard let document = CGPDFDocument(provider) else { throw CoreOCRRasterError.corrupt }
            guard !document.isEncrypted else { throw CoreOCRRasterError.protectedPDF }
            count = document.numberOfPages
        } else {
            guard let image = CGImageSourceCreateWithDataProvider(provider, nil) else { throw CoreOCRRasterError.unsupportedFormat }
            guard CGImageSourceGetCount(image) == 1 else { throw CoreOCRRasterError.multipleImageFrames }
            count = 1
        }
        try context.check()
        guard count > 0 else { throw CoreOCRRasterError.corrupt }
        return count
    }

    private func image(_ source: CGImageSource, content: ResourceContentVersion, budget: CoreOCRRasterBudget) throws -> CoreOCRRasterPage {
        guard CGImageSourceGetCount(source) == 1 else { throw CoreOCRRasterError.multipleImageFrames }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw CoreOCRRasterError.corrupt }
        try validatePixels(width: width, height: height, budget: budget)
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height)]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw CoreOCRRasterError.corrupt }
        try validatePixels(width: image.width, height: image.height, budget: budget)
        return .init(source: content.reference, page: 1, pageCount: 1, image: image, originalOrientation: orientation, pdfDPI: nil)
    }

    private func pdf(_ document: CGPDFDocument, content: ResourceContentVersion, number: Int,
                     budget: CoreOCRRasterBudget) throws -> CoreOCRRasterPage {
        guard !document.isEncrypted else { throw CoreOCRRasterError.protectedPDF }
        guard number <= document.numberOfPages, let page = document.page(at: number) else { throw CoreOCRRasterError.missingPage }
        let box = page.getBoxRect(.cropBox), rotation = page.rotationAngle
        guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else { throw CoreOCRRasterError.corrupt }
        let landscape = abs(rotation % 180) == 90
        let pointsWide = landscape ? box.height : box.width, pointsHigh = landscape ? box.width : box.height
        let scaledWidth = ceil(pointsWide * budget.pdfDPI / 72), scaledHeight = ceil(pointsHigh * budget.pdfDPI / 72)
        guard scaledWidth <= Double(budget.maximumDimension), scaledHeight <= Double(budget.maximumDimension) else {
            throw CoreOCRRasterError.pixelBudget
        }
        guard let width = Int(exactly: scaledWidth), let height = Int(exactly: scaledHeight) else {
            throw CoreOCRRasterError.pixelBudget
        }
        try validatePixels(width: width, height: height, budget: budget)
        let (rowBytes, rowOverflow) = width.multipliedReportingOverflow(by: 4)
        guard !rowOverflow else { throw CoreOCRRasterError.pixelBudget }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CoreOCRRasterError.pixelBudget }
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: width, height: height), rotate: 0,
            preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw CoreOCRRasterError.corrupt }
        return .init(source: content.reference, page: number, pageCount: document.numberOfPages,
            image: image, originalOrientation: 1, pdfDPI: budget.pdfDPI)
    }

    private func validatePixels(width: Int, height: Int, budget: CoreOCRRasterBudget) throws {
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, width > 0, height > 0, width <= budget.maximumDimension, height <= budget.maximumDimension,
              pixels <= budget.maximumPixels else { throw CoreOCRRasterError.pixelBudget }
    }
}

/// CoreGraphics只获有界随机读取回调，不给整个文件的Data指针；读取错误在返回页前重抛。
private final class CoreOCRDataProviderContext: @unchecked Sendable {
    let source: any ResourceByteSource
    let cancellation: CoreOCRCancellation
    private let lock = NSLock()
    private var failure: (any Error)?
    init(source: any ResourceByteSource, cancellation: CoreOCRCancellation) { self.source = source; self.cancellation = cancellation }
    func verifyDigest(_ expected: String) throws {
        var hasher = SHA256(), offset = 0
        while offset < source.byteCount {
            try cancellation.check()
            let requested = min(1024 * 1024, source.byteCount - offset)
            let chunk = try source.read(offset: offset, maximumByteCount: requested)
            guard !chunk.isEmpty, chunk.count <= requested else { throw CoreOCRRasterError.corrupt }
            hasher.update(data: chunk); offset += chunk.count
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expected else { throw CoreOCRRasterError.invalidSource }
        try check()
    }
    func provider() throws -> CGDataProvider {
        let pointer = Unmanaged.passRetained(self).toOpaque()
        var callbacks = CGDataProviderDirectCallbacks(version: 0, getBytePointer: nil, releaseBytePointer: nil,
            getBytesAtPosition: { info, buffer, position, count in
                guard let info else { return 0 }
                return Unmanaged<CoreOCRDataProviderContext>.fromOpaque(info).takeUnretainedValue().read(buffer, position: position, count: count)
            }, releaseInfo: { info in
                if let info { Unmanaged<CoreOCRDataProviderContext>.fromOpaque(info).release() }
            })
        guard let provider = CGDataProvider(directInfo: pointer, size: off_t(source.byteCount), callbacks: &callbacks) else {
            Unmanaged<CoreOCRDataProviderContext>.fromOpaque(pointer).release(); throw CoreOCRRasterError.corrupt
        }
        return provider
    }
    private func read(_ buffer: UnsafeMutableRawPointer, position: off_t, count: Int) -> Int {
        do {
            try cancellation.check()
            guard count >= 0, position >= 0, position <= source.byteCount else { throw CoreOCRRasterError.invalidSource }
            let available = min(count, source.byteCount - Int(position))
            var copied = 0
            while copied < available {
                try cancellation.check()
                let requested = min(1024 * 1024, available - copied)
                let chunk = try source.read(offset: Int(position) + copied, maximumByteCount: requested)
                guard !chunk.isEmpty, chunk.count <= requested else { throw CoreOCRRasterError.corrupt }
                chunk.copyBytes(to: buffer.advanced(by: copied).assumingMemoryBound(to: UInt8.self), count: chunk.count)
                copied += chunk.count
            }
            return copied
        } catch {
            lock.lock(); if failure == nil { failure = error }; lock.unlock(); return 0
        }
    }
    func check() throws {
        try cancellation.check()
        lock.lock(); let error = failure; lock.unlock()
        if let error { throw error }
        guard try source.read(offset: source.byteCount, maximumByteCount: 1).isEmpty else { throw CoreOCRRasterError.corrupt }
    }
}
