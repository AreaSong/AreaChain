import CoreContracts
import Domain
import Foundation

public struct FileImportBatchRef: Hashable, Sendable {
    public let library: LibraryID
    public let batch: UUID
    public init(library: LibraryID, batch: UUID) { self.library = library; self.batch = batch }
}
/// 只是可信宿主下的来源定位/冻结事实，不是路径授权或可跨环境复用的文件访问凭据。
public struct FileImportSourceDescriptor: Equatable, Sendable {
    public let relativePath: String
    public let identity: String
    public init(relativePath: String, identity: String) throws {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !relativePath.hasPrefix("/"), !relativePath.contains("\0"), relativePath.utf8.count <= 4096,
              !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !identity.isEmpty, identity.utf8.count <= 512, identity.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ResourceValidation.invalidLocation
        }
        self.relativePath = relativePath; self.identity = identity
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.relativePath.utf8.elementsEqual(rhs.relativePath.utf8) && lhs.identity.utf8.elementsEqual(rhs.identity.utf8)
    }
}
public struct FileImportMember: Equatable, Sendable {
    public let id: UUID
    public let source: FileImportSourceDescriptor
    public let request: LocalResourceRequest
    public var resource: ResourceSnapshot {
        guard case .create(let value) = request.mutation else { preconditionFailure("Validated resource creation") }; return value
    }
    public init(id: UUID, source: FileImportSourceDescriptor, request: LocalResourceRequest) throws {
        guard case .create(let value) = request.mutation, value.metadata.protection == .ordinary, value.content.capture == nil,
              request.reference.library == value.metadata.reference.object.library else { throw ResourceValidation.invalidMetadata }
        self.id = id; self.source = source; self.request = request
    }
}
/// 数组就是本次读取顺序；不重扫、不按名称/hash重排，不产生长期集合。
public struct FileImportBatchInput: Equatable, Sendable {
    public let reference: FileImportBatchRef
    public let observation: UUID
    public let capturedAt: Instant
    public let members: [FileImportMember]
    public init(reference: FileImportBatchRef, capturedAt: Instant, members: [FileImportMember], observation: UUID? = nil) throws {
        guard !members.isEmpty, Set(members.map(\.id)).count == members.count,
              Set(members.map(\.request.reference)).count == members.count,
              Set(members.map(\.resource.metadata.reference.object)).count == members.count,
              members.allSatisfy({ $0.request.reference.library == reference.library }) else { throw ResourceValidation.invalidMetadata }
        self.reference = reference; self.observation = observation ?? reference.batch; self.capturedAt = capturedAt; self.members = members
    }
}
public struct FileImportMemberSnapshot: Equatable, Sendable {
    public let member: FileImportMember
    public let outcome: CommitOutcome<ResourceSnapshot>?
    public init(member: FileImportMember, outcome: CommitOutcome<ResourceSnapshot>?) { self.member = member; self.outcome = outcome }
}
public struct FileImportBatchSnapshot: Equatable, Sendable {
    public let input: FileImportBatchInput
    /// 只投影原Resource请求事实，不另存一套成功计数或回执。
    public let items: [FileImportMemberSnapshot]
    public init(input: FileImportBatchInput, items: [FileImportMemberSnapshot]) throws {
        guard items.map(\.member) == input.members else { throw ResourceValidation.invalidMetadata }
        self.input = input; self.items = items
    }
}
public enum FileImportBatchPreparation: Equatable, Sendable {
    case prepared(FileImportBatchSnapshot)
    case indeterminate(FileImportBatchRef)
    case rejected(CommitRejection)
}
public enum FileImportMemberPreparation: Equatable, Sendable {
    case ready(LocalResourceRequest)
    case needsSource
    case indeterminate(CommitRequestRef)
    case published(CommitOutcome<ResourceSnapshot>)
    case rejected(CommitRejection)
}
public struct FileImportBatchPage: Equatable, Sendable {
    public let items: [FileImportBatchSnapshot]
    public let next: UUID?
    public init(items: [FileImportBatchSnapshot], next: UUID?) { self.items = items; self.next = next }
}
public protocol FileImportBatchPort: Sendable {
    func prepareFileImportBatch(_ input: FileImportBatchInput) throws -> FileImportBatchPreparation
    func readFileImportBatch(_ reference: FileImportBatchRef) throws -> FileImportBatchSnapshot?
    func listFileImportBatches(limit: Int, after: UUID?) throws -> FileImportBatchPage
    /// nil仅核对已耐久stage；已有stage恢复不再读取新source，source不是权限。
    func prepareFileImportMember(_ reference: FileImportBatchRef, member: UUID, source: (any ResourceByteSource)?) throws -> FileImportMemberPreparation
    func publishFileImportMember(_ reference: FileImportBatchRef, member: UUID) throws -> CommitOutcome<ResourceSnapshot>
    func resolveFileImportMember(_ reference: FileImportBatchRef, member: UUID) throws -> CommitOutcome<ResourceSnapshot>?
}
