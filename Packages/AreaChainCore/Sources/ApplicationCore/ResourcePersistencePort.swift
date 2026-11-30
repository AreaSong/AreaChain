import CoreContracts
import Domain
import Foundation

public struct ResourceSnapshot: Equatable, Sendable {
    public let metadata: ResourceMetadata
    public let content: ResourceContentVersion
    public init(metadata: ResourceMetadata, content: ResourceContentVersion) throws {
        guard metadata.reference.object == content.reference.object else { throw ResourceValidation.invalidVersion }
        self.metadata = metadata; self.content = content
    }
}

public struct ResourceStageInput: Sendable {
    public static let maximumInlineByteCount = 64 * 1024 * 1024
    public let request: CommitRequestRef
    public let version: ContentVersionRef
    public let filename: String
    public let mediaType: String
    public let data: Data
    public let capture: CaptureProvenance?
    public let lifecycleRevision: ObjectRevision?
    public init(request: CommitRequestRef, version: ContentVersionRef, filename: String, mediaType: String, data: Data,
                capture: CaptureProvenance? = nil, lifecycleRevision: ObjectRevision? = nil) {
        self.request = request; self.version = version; self.filename = filename; self.mediaType = mediaType; self.data = data
        self.capture = capture; self.lifecycleRevision = lifecycleRevision
    }
}

/// 宿主冻结的运行时来源，不可序列化成权限或本机路径。读取必须有界且保持同一份来源。
public protocol ResourceByteSource: Sendable {
    var byteCount: Int { get }
    func read(offset: Int, maximumByteCount: Int) throws -> Data
}
public struct ResourceStreamStageInput: Sendable {
    public let request: CommitRequestRef
    public let version: ContentVersionRef
    public let filename: String
    public let mediaType: String
    public let source: any ResourceByteSource
    public let capture: CaptureProvenance?
    public let lifecycleRevision: ObjectRevision?
    public init(request: CommitRequestRef, version: ContentVersionRef, filename: String, mediaType: String, source: any ResourceByteSource,
                capture: CaptureProvenance? = nil, lifecycleRevision: ObjectRevision? = nil) {
        self.request = request; self.version = version; self.filename = filename; self.mediaType = mediaType; self.source = source
        self.capture = capture; self.lifecycleRevision = lifecycleRevision
    }
}

public struct ResourceEdit: Equatable, Sendable {
    public let metadata: ResourceMetadata
    public let expectedRevision: ObjectRevision
    public let content: ResourceContentVersion
    public init(metadata: ResourceMetadata, expectedRevision: ObjectRevision, content: ResourceContentVersion) {
        self.metadata = metadata; self.expectedRevision = expectedRevision; self.content = content
    }
}
public struct ResourceStatusEdit: Equatable, Sendable {
    public let expected: ObjectRevisionRef
    public let newRevision: ObjectRevision
    public let modifiedAt: Instant
    public let recycled: Bool

    public let effectiveAt: Instant?

    public init(expected: ObjectRevisionRef, newRevision: ObjectRevision, modifiedAt: Instant, recycled: Bool, effectiveAt: Instant? = nil) {
        self.expected = expected; self.newRevision = newRevision; self.modifiedAt = modifiedAt; self.recycled = recycled
        self.effectiveAt = effectiveAt
    }
}

/// nil 表示资源自建立以来未经过回收，与缺少见证是不同的值。
public struct ResourceLifecycleWitness: Equatable, Hashable, Sendable {
    public let object: ObjectRef
    public let revision: ObjectRevision?

    public init(object: ObjectRef, revision: ObjectRevision?) {
        self.object = object; self.revision = revision
    }

    public init(_ metadata: ResourceMetadata) { self.init(object: metadata.reference.object, revision: metadata.lifecycleRevision) }
}

public enum LocalResourceMutation: Equatable, Sendable {
    case create(ResourceSnapshot), edit(ResourceEdit), setRecycled(ResourceStatusEdit)
}
public struct LocalResourceRequest: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let mutation: LocalResourceMutation
    public init(reference: CommitRequestRef, mutation: LocalResourceMutation) { self.reference = reference; self.mutation = mutation }
}
public enum ResourceTargetLookup: Equatable, Sendable { case reference(ObjectRef), name(String) }
public struct ResourcePage: Equatable, Sendable {
    public let items: [ResourceSnapshot]
    public let next: ObjectID?
    public init(items: [ResourceSnapshot], next: ObjectID?) { self.items = items; self.next = next }
}
public struct ResourceRead: Equatable, Sendable {
    public let snapshot: ResourceSnapshot
    public let content: ResourceContentVersion
    /// nil表示实际分块校验通过但超出内联处理预算，不能解释成空文件或缺失字节。
    public let bytes: Data?
    public init(snapshot: ResourceSnapshot, content: ResourceContentVersion, bytes: Data?) {
        self.snapshot = snapshot; self.content = content; self.bytes = bytes
    }
}

/// 已核对固定内容的本机有界读取，不是生产访问授权，也不暴露受管路径。
public struct ResourceVersionRead: Sendable {
    public static let maximumReadByteCount = 1024 * 1024
    public let content: ResourceContentVersion
    public let source: any ResourceByteSource
    public init(content: ResourceContentVersion, source: any ResourceByteSource) { self.content = content; self.source = source }
}

/// 普通临时合成资料库；stage只准备字节，commit才发布资源/版本/请求事实。
public protocol ResourcePersistencePort: Sendable {
    func stageResource(_ input: ResourceStageInput) throws -> ResourceContentVersion
    func stageResource(_ input: ResourceStreamStageInput) throws -> ResourceContentVersion
    func readResource(_ reference: ObjectRef) throws -> ResourceSnapshot?
    func readResourceTarget(_ lookup: ResourceTargetLookup) throws -> ResourceSnapshot
    func listResources(limit: Int, after: ObjectID?) throws -> ResourcePage
    func openResource(_ reference: ContentReference) throws -> ResourceRead
    func openResourceVersion(_ reference: ContentVersionRef) throws -> ResourceVersionRead
    /// 受限读取在打开和核对受管字节前检查该固定版本的大小。
    func openResourceVersion(_ reference: ContentVersionRef, maximumByteCount: Int) throws -> ResourceVersionRead
    func commitResource(_ request: LocalResourceRequest) throws -> CommitOutcome<ResourceSnapshot>
    func resolveResource(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>?
}

/// 回收态预览只接受所见墓碑，不授予编辑或再次读取源的能力。
public protocol ResourceRecyclingPort: Sendable {
    func readRecycledResourceTarget(_ lookup: ResourceTargetLookup) throws -> ResourceSnapshot
    func listRecycledResources(limit: Int, after: ObjectID?) throws -> ResourcePage
    func inspectRecycledResource(_ expected: ObjectRevisionRef, version: ContentVersionRef?) throws -> ResourceRead
}

extension ResourcePersistencePort {
    public func activeLifecycle(for object: ObjectRef) throws -> ResourceLifecycleWitness {
        guard let value = try readResource(object), value.metadata.reference.object == object,
              value.metadata.protection == .ordinary, !value.metadata.isRecycled else { throw ResourceValidation.unavailableLifecycle }
        return .init(value.metadata)
    }

    public func requireActiveLifecycle(_ witness: ResourceLifecycleWitness) throws {
        guard try activeLifecycle(for: witness.object) == witness else { throw ResourceValidation.unavailableLifecycle }
    }

    public func openResourceVersion(_ reference: ContentVersionRef, maximumByteCount: Int) throws -> ResourceVersionRead {
        throw ResourceValidation.versionUnavailable
    }
}
