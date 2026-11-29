import CoreContracts
import Foundation

/// 保护意图是业务数据，不是解锁状态、授权或已经完成加密的证明。
public enum RecordProtection: String, Equatable, Sendable { case ordinary, `private` }

public enum RecordValidation: Error, Equatable, Sendable {
    case invalidOwner, emptyContent, unsupportedProtection, invalidCreationTime
}

public struct RecordMetadata: Equatable, Sendable {
    public let reference: ObjectRevisionRef
    public let title: String?
    public let day: CivilDate
    public let createdAt: Instant
    public let modifiedAt: Instant
    public let protection: RecordProtection
    public let isRecycled: Bool

    public init(reference: ObjectRevisionRef, title: String?, day: CivilDate, createdAt: Instant, modifiedAt: Instant,
                protection: RecordProtection = .ordinary, isRecycled: Bool = false) {
        self.reference = reference
        self.title = title.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        self.day = day; self.createdAt = createdAt; self.modifiedAt = modifiedAt; self.protection = protection
        self.isRecycled = isRecycled
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && literalTitleEqual(lhs.title, rhs.title) && lhs.day == rhs.day &&
            lhs.createdAt == rhs.createdAt && lhs.modifiedAt == rhs.modifiedAt && lhs.protection == rhs.protection &&
            lhs.isRecycled == rhs.isRecycled
    }

    public static func literalTitleEqual(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none): true
        case (.some(let left), .some(let right)): left.utf8.elementsEqual(right.utf8)
        default: false
        }
    }
}
