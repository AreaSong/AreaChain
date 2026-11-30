import CoreContracts
import Foundation

public enum ResourceProtection: String, Sendable { case ordinary, `private` }
public enum ResourceValidation: Error, Equatable, Sendable {
    case invalidMetadata, invalidVersion, unsupportedProtection, missingBytes, corruptBytes, invalidLocation
    case byteBudget, versionUnavailable, unavailableLifecycle
}

public struct ResourceMetadata: Equatable, Sendable {
    public let reference: ObjectRevisionRef
    public let name: String
    public let notes: String
    public let createdAt: Instant
    public let modifiedAt: Instant
    public let protection: ResourceProtection
    public let isRecycled: Bool
    public let lifecycleRevision: ObjectRevision?
    public init(reference: ObjectRevisionRef, name: String, notes: String = "", createdAt: Instant,
                modifiedAt: Instant, protection: ResourceProtection = .ordinary, isRecycled: Bool = false,
                lifecycleRevision: ObjectRevision? = nil) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, modifiedAt.value >= createdAt.value, !isRecycled || lifecycleRevision != nil else {
            throw ResourceValidation.invalidMetadata
        }
        self.reference = reference; self.name = name; self.notes = notes
        self.createdAt = createdAt; self.modifiedAt = modifiedAt; self.protection = protection
        self.isRecycled = isRecycled; self.lifecycleRevision = lifecycleRevision
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.notes.utf8.elementsEqual(rhs.notes.utf8) &&
            lhs.createdAt == rhs.createdAt && lhs.modifiedAt == rhs.modifiedAt && lhs.protection == rhs.protection &&
            lhs.isRecycled == rhs.isRecycled && lhs.lifecycleRevision == rhs.lifecycleRevision
    }
}

/// 不可变版本描述不是可用字节或访问资格；存储端还须核对受管内容。
public struct ResourceContentVersion: Equatable, Sendable {
    public let reference: ContentVersionRef
    public let filename: String
    public let mediaType: String
    public let byteCount: Int
    public let digest: String
    public let capture: CaptureProvenance?
    public init(reference: ContentVersionRef, filename: String, mediaType: String, byteCount: Int, digest: String,
                capture: CaptureProvenance? = nil) throws {
        guard !filename.isEmpty, !mediaType.isEmpty, byteCount >= 0, digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw ResourceValidation.invalidVersion
        }
        self.reference = reference; self.filename = filename; self.mediaType = mediaType; self.byteCount = byteCount; self.digest = digest
        self.capture = capture
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.filename.utf8.elementsEqual(rhs.filename.utf8) &&
            lhs.mediaType.utf8.elementsEqual(rhs.mediaType.utf8) && lhs.byteCount == rhs.byteCount && lhs.digest == rhs.digest && lhs.capture == rhs.capture
    }
}
