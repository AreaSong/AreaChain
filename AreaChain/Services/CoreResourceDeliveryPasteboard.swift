import AppKit
import ApplicationCore
import CryptoKit
import Foundation
import UniformTypeIdentifiers

@MainActor struct CoreResourceDeliveryPasteboardIO {
    var changeCount: () -> Int
    var clear: () -> Int
    var write: ([NSPasteboardItem]) -> Bool
    var items: () -> [NSPasteboardItem]?
    var data: (NSPasteboardItem, NSPasteboard.PasteboardType) -> Data?
    init(board: NSPasteboard) {
        changeCount = { board.changeCount }; clear = { board.clearContents() }; write = { board.writeObjects($0) }
        items = { board.pasteboardItems }; data = { $0.data(forType: $1) }
    }

    func publish(_ bytes: Data, type: NSPasteboard.PasteboardType) throws -> (cleared: Int, success: Bool) {
        let item = NSPasteboardItem()
        guard item.setData(bytes, forType: type) else { throw CoreResourceDeliveryFailure.failed }
        let cleared = clear()
        return (cleared, write([item]))
    }

    func writeText(_ text: String) throws {
        let bytes = Data(text.utf8)
        guard bytes.count <= CoreResourceDeliveryPasteboard.maximumBytes else { throw CoreResourceDeliveryFailure.byteBudget }
        let result = try publish(bytes, type: .string)
        guard result.success else { throw CoreResourceDeliveryFailure.failed }
        let written = changeCount()
        guard let items = items(), items.count == 1, items[0].types == [.string],
              data(items[0], .string) == bytes, changeCount() == written else { throw CoreResourceDeliveryFailure.uncertain }
    }
}

/// 命名板是QA输出隔离，不是加密或私密存储；缺省和系统通用名称在打开前拒绝。
@MainActor final class CoreResourceDeliveryPasteboard {
    private struct Intent {
        let bytes: Data
        let type: NSPasteboard.PasteboardType
        let digest: String
        var originalChange: Int
        var writtenChange: Int?
    }
    let name: String
    private let io: CoreResourceDeliveryPasteboardIO
    private var intents: [UUID: Intent] = [:]
    nonisolated static let maximumBytes = ResourceStageInput.maximumInlineByteCount
    init(name: String?, io: CoreResourceDeliveryPasteboardIO? = nil) throws {
        guard let name, name.hasPrefix("com.areachain.privacy-qa."), name.contains(".delivery."),
              name.utf8.count <= 240, !name.contains("\0") else { throw CoreResourceDeliveryFailure.unavailable }
        self.name = name; self.io = io ?? .init(board: NSPasteboard(name: .init(name)))
    }
    var changeCount: Int { io.changeCount() }
    func writeText(_ text: String) throws { try io.writeText(text) }
    func write(_ id: UUID, payload: CoreResourceDeliveryPayload, expectedChange: Int,
               text: Bool = false) async throws -> CoreResourceDeliveryReceipt {
        let type: NSPasteboard.PasteboardType = text ? .string : .init(UTType(mimeType: payload.mediaType)?.identifier ?? UTType.data.identifier)
        let bytes: Data
        if let original = intents[id] {
            guard original.digest == payload.digest, original.type == type, original.bytes.count == payload.byteCount else {
                throw CoreResourceDeliveryFailure.invalidInput
            }
            if let receipt = try resolve(id) { return receipt }; bytes = original.bytes
        } else {
            guard changeCount == expectedChange else { throw CoreResourceDeliveryFailure.changed }
            let read = Task.detached { try Self.materialize(payload) }
            bytes = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() }
            try Task.checkCancellation()
            if let existing = intents[id] {
                guard existing.digest == payload.digest, existing.type == type, existing.bytes == bytes else {
                    throw CoreResourceDeliveryFailure.invalidInput
                }
            } else { intents[id] = .init(bytes: bytes, type: type, digest: payload.digest, originalChange: expectedChange) }
        }
        try Task.checkCancellation()
        guard var intent = intents[id], changeCount == intent.originalChange else { throw CoreResourceDeliveryFailure.changed }
        try payload.verifyLifecycle()
        let (cleared, success) = try io.publish(bytes, type: type)
        if !success, changeCount == cleared {
            intent.originalChange = cleared; intent.writtenChange = nil; intents[id] = intent
            throw CoreResourceDeliveryFailure.failed
        }
        intent.writtenChange = changeCount; intents[id] = intent
        guard success else { throw CoreResourceDeliveryFailure.uncertain }
        do {
            guard let receipt = try resolve(id) else { throw CoreResourceDeliveryFailure.uncertain }
            return receipt
        } catch {
            // 写入已发生；首次回执不可读或冲突须先保留未知，再由原身份核对事实。
            throw CoreResourceDeliveryFailure.uncertain
        }
    }
    func resolve(_ id: UUID) throws -> CoreResourceDeliveryReceipt? {
        guard let intent = intents[id] else { return nil }
        guard let written = intent.writtenChange else { return nil }
        // 板级types包含系统按需转换的PNG/TIFF别名；实际声明的唯一项目仍须精确匹配。
        guard changeCount == written else { throw CoreResourceDeliveryFailure.changed }
        guard let items = io.items() else { throw CoreResourceDeliveryFailure.unavailable }
        guard items.count == 1, items[0].types == [intent.type] else { throw CoreResourceDeliveryFailure.changed }
        guard let bytes = io.data(items[0], intent.type) else { throw CoreResourceDeliveryFailure.unavailable }
        guard bytes == intent.bytes else {
            throw CoreResourceDeliveryFailure.changed
        }
        return .init(destination: name, byteCount: bytes.count, digest: intent.digest)
    }
    nonisolated private static func materialize(_ payload: CoreResourceDeliveryPayload) throws -> Data {
        guard payload.byteCount >= 0, payload.byteCount <= maximumBytes, payload.source.byteCount == payload.byteCount else {
            throw CoreResourceDeliveryFailure.byteBudget
        }
        var bytes = Data(), hasher = SHA256()
        while bytes.count < payload.byteCount {
            try Task.checkCancellation()
            let count = min(1024 * 1024, payload.byteCount - bytes.count)
            let part = try payload.read(offset: bytes.count, maximumByteCount: count)
            guard !part.isEmpty, part.count <= count else { throw CoreResourceDeliveryFailure.integrity }
            bytes.append(part); hasher.update(data: part)
        }
        guard try payload.read(offset: payload.byteCount, maximumByteCount: 1).isEmpty,
              hasher.finalize().map({ String(format: "%02x", $0) }).joined() == payload.digest else {
            throw CoreResourceDeliveryFailure.integrity
        }
        return bytes
    }
}

struct CoreResourceDeliveryData: ResourceByteSource {
    let data: Data
    var byteCount: Int { data.count }
    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        guard offset >= 0, offset <= data.count, maximumByteCount > 0 else { throw CoreResourceDeliveryFailure.integrity }
        return data.subdata(in: offset..<(offset + min(1024 * 1024, maximumByteCount, data.count - offset)))
    }
}
