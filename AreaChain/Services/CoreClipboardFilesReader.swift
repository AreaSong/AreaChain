import AppKit
import ApplicationCore
import CoreContracts
import Darwin
import Domain
import Foundation
import os

/// 只读取显式QA命名板中的file-url表示，路径仍必须经过原来源根准入。
@MainActor final class CoreClipboardFilesReader {
    let name: String
    nonisolated let sourceReader: CoreResourceSourceReader
    nonisolated let library: LibraryID
    private let board: NSPasteboard
    private let hashCheckpoint: @Sendable (Int) throws -> Void
    private let retired = OSAllocatedUnfairLock(initialState: false)
    init(name: String, sourceReader: CoreResourceSourceReader, library: LibraryID,
         hashCheckpoint: @escaping @Sendable (Int) throws -> Void = { _ in }) throws {
        guard name.hasPrefix("com.areachain.privacy-qa."), name.contains(".clipboard."),
              name.utf8.count <= 240, !name.contains("\0") else { throw CoreClipboardFailure.unavailable }
        self.name = name; self.sourceReader = sourceReader; self.library = library; self.hashCheckpoint = hashCheckpoint
        board = NSPasteboard(name: .init(name))
    }
    func retire() { retired.withLock { $0 = true } }

    private nonisolated func requireActive() throws {
        guard !retired.withLock({ $0 }) else { throw CoreClipboardFailure.unavailable }
    }

    func observe() async throws -> CoreFileImportObservation {
        try requireActive()
        try Task.checkCancellation()
        let before = board.changeCount
        guard let items = board.pasteboardItems, !items.isEmpty else { throw CoreClipboardFailure.unsupported }
        let urls = try items.map { item -> URL in
            guard item.types.contains(.fileURL), let data = item.data(forType: .fileURL),
                  let text = String(data: data, encoding: .utf8), text.data(using: .utf8) == data,
                  let url = URL(string: text), url.isFileURL else { throw CoreClipboardFailure.unsupported }
            _ = try CoreClipboardFileInput.relativePath(url, reader: sourceReader)
            return url
        }
        guard before == board.changeCount else { throw CoreClipboardFailure.changed }
        let reader = sourceReader, library = library, checkpoint = hashCheckpoint, capturedAt = try Instant(Date())
        let work = Task.detached(priority: .userInitiated) {
            try CoreClipboardFileInput.freeze(urls: urls, reader: reader, library: library, capturedAt: capturedAt, checkpoint: checkpoint)
        }
        let result = try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
        try requireActive()
        try Task.checkCancellation()
        guard before == board.changeCount else { throw CoreClipboardFailure.changed }
        return result
    }
    nonisolated func source(for member: FileImportMember) throws -> CoreResourceFileSource {
        try requireActive()
        guard member.request.reference.library == library else { throw CoreClipboardFailure.invalidTarget }
        let url = sourceReader.root.appendingPathComponent(member.source.relativePath)
        _ = try CoreClipboardFileInput.relativePath(url, reader: sourceReader)
        let source = try sourceReader.open(url)
        do {
            try requireActive()
            guard source.frozenIdentity.utf8.elementsEqual(member.source.identity.utf8),
                  source.byteCount == member.resource.content.byteCount else { throw CoreResourceSourceError.changed }
            return source
        } catch {
            source.close()
            throw error
        }
    }
    /// 只在明确来源根中新建本次样本；O_EXCL不接管已有目录或覆盖已有文件。
    @discardableResult func sample() async throws -> CoreFileImportObservation {
        try requireActive()
        let root = sourceReader.root
        let work = Task.detached(priority: .userInitiated) { try Self.createSample(root: root) }
        let urls = try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
        try requireActive()
        try Task.checkCancellation()
        let items = urls.map { url in
            let item = NSPasteboardItem(); item.setData(Data(url.absoluteString.utf8), forType: .fileURL); return item
        }
        board.clearContents()
        guard board.writeObjects(items) else { throw CoreClipboardFailure.unavailable }
        return try await observe()
    }
    private nonisolated static func createSample(root: URL) throws -> [URL] {
        try Task.checkCancellation()
        let parent = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw CoreResourceSourceError.unavailable }; defer { Darwin.close(parent) }
        let folder = "clipboard-files-" + UUID().uuidString
        guard mkdirat(parent, folder, S_IRWXU) == 0 else { throw CoreResourceSourceError.unavailable }
        let directory = openat(parent, folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw CoreResourceSourceError.unavailable }; defer { Darwin.close(directory) }
        let samples = [("First 中文.txt", Data("Synthetic files / 合成文件\n".utf8)), ("Empty.bin", Data()),
                       ("Same bytes.txt", Data("Synthetic files / 合成文件\n".utf8))]
        for (name, bytes) in samples { try write(bytes, name: name, directory: directory) }
        guard fsync(directory) == 0, fsync(parent) == 0 else { throw CoreResourceSourceError.unavailable }
        return samples.map { root.appendingPathComponent(folder).appendingPathComponent($0.0) }
    }
    private nonisolated static func write(_ bytes: Data, name: String, directory: Int32) throws {
        try Task.checkCancellation()
        let descriptor = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw CoreResourceSourceError.unavailable }; defer { Darwin.close(descriptor) }
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                try Task.checkCancellation()
                let count = Darwin.write(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                guard count > 0 else { throw CoreResourceSourceError.unavailable }; offset += count
            }
        }
        guard fsync(descriptor) == 0 else { throw CoreResourceSourceError.unavailable }
    }
}
