import CoreContracts
import Domain
import Foundation

/// 每次观测都分配独立身份；内容hash、历史去重身份和系统changeCount均不能代替它。
public struct ClipboardObservation: Equatable, Sendable {
    public let id: UUID
    public let capturedAt: Instant
    public let representation: String
    public let byteCount: Int
    public let digest: String
    public init(id: UUID, capturedAt: Instant, representation: String, byteCount: Int, digest: String) throws {
        guard !representation.isEmpty, byteCount > 0, digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw ResourceValidation.invalidMetadata
        }
        self.id = id; self.capturedAt = capturedAt; self.representation = representation
        self.byteCount = byteCount; self.digest = digest
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.capturedAt == rhs.capturedAt && lhs.byteCount == rhs.byteCount && lhs.digest == rhs.digest &&
            lhs.representation.utf8.elementsEqual(rhs.representation.utf8)
    }
}

public struct ClipboardRetentionInput: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let observation: ClipboardObservation
    public let metadata: ResourceMetadata
    public let version: ContentVersionRef
    public let filename: String
    public let mediaType: String
    public init(reference: CommitRequestRef, observation: ClipboardObservation, metadata: ResourceMetadata,
                version: ContentVersionRef, filename: String, mediaType: String) throws {
        guard reference.library == metadata.reference.object.library, metadata.reference.object == version.object,
              !filename.isEmpty, !mediaType.isEmpty else { throw ResourceValidation.invalidMetadata }
        guard metadata.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
        self.reference = reference; self.observation = observation; self.metadata = metadata; self.version = version
        self.filename = filename; self.mediaType = mediaType
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.observation == rhs.observation && lhs.metadata == rhs.metadata && lhs.version == rhs.version &&
            lhs.filename.utf8.elementsEqual(rhs.filename.utf8) && lhs.mediaType.utf8.elementsEqual(rhs.mediaType.utf8)
    }
    package func request(content: ResourceContentVersion) throws -> LocalResourceRequest {
        guard content.reference == version, content.capture == nil, content.byteCount == observation.byteCount,
              content.digest == observation.digest, content.filename.utf8.elementsEqual(filename.utf8),
              content.mediaType.utf8.elementsEqual(mediaType.utf8) else { throw ResourceValidation.corruptBytes }
        return try .init(reference: reference, mutation: .create(.init(metadata: metadata, content: content)))
    }
}
public struct ClipboardRetentionSnapshot: Equatable, Sendable {
    public let input: ClipboardRetentionInput
    public let request: LocalResourceRequest
    public let publication: CommitOutcome<ResourceSnapshot>?
    public init(input: ClipboardRetentionInput, request: LocalResourceRequest, publication: CommitOutcome<ResourceSnapshot>? = nil) throws {
        guard case .create(let value) = request.mutation, try input.request(content: value.content) == request else {
            throw ResourceValidation.invalidMetadata
        }
        self.input = input; self.request = request; self.publication = publication
    }
}
public enum ClipboardRetentionPreparation: Equatable, Sendable {
    case prepared(ClipboardRetentionSnapshot)
    case indeterminate(CommitRequestRef)
    case rejected(CommitRejection)
}
public struct ClipboardRetentionPage: Equatable, Sendable {
    public let items: [ClipboardRetentionSnapshot]
    public let next: CommitRequestRef?
    public init(items: [ClipboardRetentionSnapshot], next: CommitRequestRef?) { self.items = items; self.next = next }
}
/// 正式保留与正文引用是两次明确提交；此端口只耐久准备并发布普通资源，不读系统剪贴板。
public protocol ClipboardRetentionPort: Sendable {
    func prepareClipboardRetention(_ input: ClipboardRetentionInput, bytes: any ResourceByteSource) throws -> ClipboardRetentionPreparation
    func readClipboardRetention(_ reference: CommitRequestRef) throws -> ClipboardRetentionSnapshot?
    func listClipboardRetentions(observation: UUID?, limit: Int, after: CommitRequestRef?) throws -> ClipboardRetentionPage
    func publishClipboardRetention(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>
    func resolveClipboardRetention(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>?
}
