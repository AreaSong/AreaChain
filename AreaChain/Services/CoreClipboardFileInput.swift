import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation

struct CoreFileImportCollectionInput: Equatable, Sendable {
    let title: String
    let mode: FileImportCollectionMode
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title.utf8.elementsEqual(rhs.title.utf8) && lhs.mode == rhs.mode
    }
}

struct CoreFileImportObservation: Sendable {
    let input: FileImportBatchInput
    /// 新明确导入重新分配目标；恢复只用已准备的原input，不经过此入口。
    func executionInput(at date: Date = .now, collection: CoreFileImportCollectionInput? = nil) throws -> FileImportBatchInput {
        let now = try Instant(date), library = input.reference.library
        let members = try input.members.map { original -> FileImportMember in
            let old = original.resource.content, object = ObjectRef(library: library, object: .fresh())
            let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()),
                name: old.filename, createdAt: now, modifiedAt: now, protection: .ordinary)
            let content = try ResourceContentVersion(reference: .init(object: object, contentRevision: .fresh()),
                filename: old.filename, mediaType: old.mediaType, byteCount: old.byteCount, digest: old.digest)
            let request = LocalResourceRequest(reference: .init(library: library, invocation: .fresh(), request: .fresh()),
                mutation: .create(try .init(metadata: metadata, content: content)))
            return try .init(id: UUID(), source: original.source, request: request)
        }
        let request: LocalCollectionRequest? = try collection.map { options in
            let object = ObjectRef(library: library, object: .fresh())
            let targets = members.map { member -> CollectionMember in
                let version = member.resource.content.reference
                let reference: ContentReference = options.mode == .current ? .current(version.object) : .fixed(version)
                return .init(id: .fresh(), target: .resource(reference))
            }
            let value = try ManualCollectionSnapshot(reference: .init(object: object, revision: .fresh()),
                title: options.title, createdAt: now, modifiedAt: now, members: targets)
            return .init(reference: .init(library: library, invocation: .fresh(), request: .fresh()), mutation: .create(value))
        }
        return try .init(reference: .init(library: library, batch: UUID()), capturedAt: input.capturedAt,
                         members: members, observation: input.observation, collectionRequest: request)
    }
}

enum CoreClipboardFileInput {
    /// 逐文件固定FD、分块校验后立即释放；stage需要字节时按同身份惰性重开。
    static func freeze(urls: [URL], reader: CoreResourceSourceReader, library: LibraryID, capturedAt: Instant,
                       checkpoint: @Sendable (Int) throws -> Void = { _ in }) throws -> CoreFileImportObservation {
        guard !urls.isEmpty else { throw CoreClipboardFailure.unsupported }
        var members: [FileImportMember] = []
        for (index, url) in urls.enumerated() {
            try Task.checkCancellation()
            let path = try relativePath(url, reader: reader)
            let source = try reader.open(url)
            defer { source.close() }
            let digest = try digest(source, index: index, checkpoint: checkpoint)
            let object = ObjectRef(library: library, object: .fresh())
            let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: source.filename,
                createdAt: capturedAt, modifiedAt: capturedAt, protection: .ordinary)
            let content = try ResourceContentVersion(reference: .init(object: object, contentRevision: .fresh()),
                filename: source.filename, mediaType: source.mediaType, byteCount: source.byteCount, digest: digest)
            let request = LocalResourceRequest(reference: .init(library: library, invocation: .fresh(), request: .fresh()),
                mutation: .create(try .init(metadata: metadata, content: content)))
            members.append(try .init(id: UUID(), source: .init(relativePath: path, identity: source.frozenIdentity), request: request))
        }
        try Task.checkCancellation()
        return try .init(input: .init(reference: .init(library: library, batch: UUID()), capturedAt: capturedAt, members: members))
    }
    static func relativePath(_ url: URL, reader: CoreResourceSourceReader) throws -> String {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host?.lowercased() == "localhost",
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil else {
            throw CoreResourceSourceError.unsafeSource
        }
        // standardizedFileURL会重新转义保留字符；必须先拒原URL已解码组件中的分隔符和NUL。
        guard url.pathComponents.dropFirst().allSatisfy(safeComponent) else { throw CoreResourceSourceError.unsafeSource }
        let parts = url.standardizedFileURL.pathComponents, root = reader.root.pathComponents
        guard parts.count > root.count,
              zip(root, parts).allSatisfy({ $0.utf8.elementsEqual($1.utf8) }) else { throw CoreResourceSourceError.outsideRoot }
        let relative = Array(parts.dropFirst(root.count)), path = relative.joined(separator: "/")
        // URL会解码转义分隔符；在任何open/hash前应用耐久描述符的组件约束。
        guard path.utf8.count <= 4096, relative.allSatisfy(safeComponent) else { throw CoreResourceSourceError.unsafeSource }
        return path
    }
    private static func safeComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\0")
    }
    private static func digest(_ source: CoreResourceFileSource, index: Int,
                               checkpoint: @Sendable (Int) throws -> Void) throws -> String {
        var hash = SHA256(), offset = 0
        repeat {
            try Task.checkCancellation(); try checkpoint(index)
            let data = try source.read(offset: offset, maximumByteCount: 1024 * 1024)
            if offset < source.byteCount {
                guard !data.isEmpty else { throw CoreResourceSourceError.changed }
                hash.update(data: data); offset += data.count
            } else {
                guard data.isEmpty else { throw CoreResourceSourceError.changed }; break
            }
        } while true
        try Task.checkCancellation()
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
