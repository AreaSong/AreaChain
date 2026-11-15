import AppKit
import ApplicationCore
import CryptoKit
import Domain
import Foundation

struct CoreClipboardSnapshot: Sendable, Identifiable {
    let observation: ClipboardObservation
    let bytes: Data
    let filename: String
    let mediaType: String
    var id: UUID { observation.id }
    var text: String? { mediaType == "text/plain" ? String(data: bytes, encoding: .utf8) : nil }
}
struct CoreClipboardBytes: ResourceByteSource {
    let data: Data
    var byteCount: Int { data.count }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        try Task.checkCancellation()
        guard offset >= 0, offset <= data.count, maximumByteCount > 0 else { throw ResourceValidation.invalidVersion }
        return data.subdata(in: offset..<min(data.count, offset + min(maximumByteCount, 1024 * 1024)))
    }
}
enum CoreClipboardFailure: Error, Equatable { case unavailable, changed, unsupported, busy, invalidTarget }
enum CoreClipboardOriginalFormat: String, CaseIterable, Sendable {
    case html, rtf
    var type: NSPasteboard.PasteboardType { self == .html ? .html : .rtf }
    var mediaType: String { self == .html ? "text/html" : "application/rtf" }
    var filename: String { "clipboard." + rawValue }
    static func matches(_ snapshot: CoreClipboardSnapshot) -> Bool {
        allCases.contains { snapshot.observation.representation == $0.type.rawValue && snapshot.mediaType == $0.mediaType && snapshot.filename == $0.filename }
    }
}

/// QA命名板仅在显式动作中读取；从不构造通用板，也不启动全局监听。
@MainActor final class CoreClipboardObservationReader {
    let name: String
    private let board: NSPasteboard
    private let originalData: (NSPasteboardItem, NSPasteboard.PasteboardType) -> Data?
    init(name: String?, originalData: @escaping (NSPasteboardItem, NSPasteboard.PasteboardType) -> Data? = { $0.data(forType: $1) }) throws {
        guard let name, name.hasPrefix("com.areachain.privacy-qa."), name.contains(".clipboard."),
              name.utf8.count <= 240, !name.contains("\0") else { throw CoreClipboardFailure.unavailable }
        self.name = name; board = NSPasteboard(name: .init(name)); self.originalData = originalData
    }
    func observeOriginal(_ format: CoreClipboardOriginalFormat) throws -> CoreClipboardSnapshot {
        let before = board.changeCount
        guard let items = board.pasteboardItems, items.count == 1, let item = items.first,
              item.types.contains(format.type), let data = originalData(item, format.type) else { throw CoreClipboardFailure.unsupported }
        guard before == board.changeCount else { throw CoreClipboardFailure.changed }
        return try Self.freezeOriginal(data: data, format: format, capturedAt: .now)
    }
    static func freezeOriginal(data: Data, format: CoreClipboardOriginalFormat, capturedAt: Date) throws -> CoreClipboardSnapshot {
        guard !data.isEmpty, data.count <= ResourceStageInput.maximumInlineByteCount else { throw CoreClipboardFailure.unsupported }
        let observation = try ClipboardObservation(id: UUID(), capturedAt: .init(capturedAt), representation: format.type.rawValue,
            byteCount: data.count, digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        return .init(observation: observation, bytes: data, filename: format.filename, mediaType: format.mediaType)
    }
    func sampleOriginal(_ format: CoreClipboardOriginalFormat) throws -> CoreClipboardSnapshot {
        let item = NSPasteboardItem()
        for representation in CoreClipboardOriginalFormat.allCases {
            item.setData(try Self.sampleBytes(representation), forType: representation.type)
        }
        item.setString("Separate plain text / 独立纯文本", forType: .string)
        board.clearContents()
        guard board.writeObjects([item]) else { throw CoreClipboardFailure.unavailable }
        return try observeOriginal(format)
    }
    static func sampleBytes(_ format: CoreClipboardOriginalFormat) throws -> Data {
        if format == .html {
            let source = "<!doctype html><meta charset=utf-16><p>Original HTML 原始字节</p><script>window.__ARCHIVE_ONLY__=true</script><img src=https://archive.invalid/never-fetch.png>"
            guard let bytes = source.data(using: .utf16LittleEndian) else { throw CoreClipboardFailure.unavailable }
            return Data([0xff, 0xfe]) + bytes
        }
        return Data("{\\rtf1\\ansi\\ansicpg1252 Original RTF \\'e9 \\u20013?\\u25991?\\par /image save **literal**}".utf8)
    }
    func observe(text: Bool = false) throws -> CoreClipboardSnapshot {
        let before = board.changeCount
        guard let items = board.pasteboardItems, items.count == 1, let item = items.first,
              item.types.contains(text ? .string : .png), let data = item.data(forType: text ? .string : .png), !data.isEmpty,
              data.count <= ResourceStageInput.maximumInlineByteCount else { throw CoreClipboardFailure.unsupported }
        guard before == board.changeCount else { throw CoreClipboardFailure.changed }
        return try text ? Self.freezeText(data: data, capturedAt: .now) : Self.freeze(data: data, capturedAt: .now)
    }
    static func freezeText(data: Data, capturedAt: Date) throws -> CoreClipboardSnapshot {
        guard !data.isEmpty, data.count <= ResourceStageInput.maximumInlineByteCount,
              let text = String(data: data, encoding: .utf8), Data(text.utf8) == data else { throw CoreClipboardFailure.unsupported }
        let observation = try ClipboardObservation(id: UUID(), capturedAt: .init(capturedAt), representation: "public.utf8-plain-text",
            byteCount: data.count, digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        return .init(observation: observation, bytes: data, filename: "clipboard.txt", mediaType: "text/plain")
    }
    func sampleText() throws -> CoreClipboardSnapshot {
        let text = "  CLIPBOARD TEXT 剪贴板文字\n\n/image save --format png\n# literal **Markdown** e\u{301}  \n"
        let item = NSPasteboardItem(); item.setData(Data(text.utf8), forType: .string)
        board.clearContents()
        guard board.writeObjects([item]) else { throw CoreClipboardFailure.unavailable }
        return try observe(text: true)
    }
    static func freeze(data: Data, capturedAt: Date) throws -> CoreClipboardSnapshot {
        guard !data.isEmpty, data.count <= ResourceStageInput.maximumInlineByteCount else { throw CoreClipboardFailure.unavailable }
        let observation = try ClipboardObservation(id: UUID(), capturedAt: .init(capturedAt), representation: "public.png",
            byteCount: data.count, digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        return .init(observation: observation, bytes: data, filename: "clipboard.png", mediaType: "image/png")
    }
    func sample() throws -> CoreClipboardSnapshot {
        let image = NSImage(size: .init(width: 640, height: 320))
        image.lockFocus()
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 640, height: 320).fill()
        NSColor.systemBlue.setFill(); NSRect(x: 32, y: 32, width: 576, height: 96).fill()
        ("CLIPBOARD SAMPLE 剪贴板示例" as NSString).draw(at: .init(x: 36, y: 190),
            withAttributes: [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.black])
        image.unlockFocus()
        guard let data = ImageBytes.png(from: image) else { throw CoreClipboardFailure.unavailable }
        let item = NSPasteboardItem(); item.setData(data, forType: .png)
        board.clearContents()
        guard board.writeObjects([item]) else { throw CoreClipboardFailure.unavailable }
        return try observe()
    }
}
