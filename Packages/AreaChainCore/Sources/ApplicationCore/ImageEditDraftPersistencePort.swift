import CoreContracts
import Domain
import Foundation

public enum ImageEditDraftIdentityTag {
    public enum Draft {}
    public enum Revision {}
}
public typealias ImageEditDraftID = Identity<ImageEditDraftIdentityTag.Draft>
public typealias ImageEditDraftRevision = Identity<ImageEditDraftIdentityTag.Revision>
public struct ImageEditDraftRef: Hashable, Sendable {
    public let library: LibraryID
    public let draft: ImageEditDraftID
    public init(library: LibraryID, draft: ImageEditDraftID) { self.library = library; self.draft = draft }
}
/// 正式输出savepoint的明确前像；UUID只比较身份，不代表先后顺序。
public struct ImageEditDraftSavepoint: Equatable, Sendable {
    public let generation: UUID
    public let operations: [ImageEditOperation]
    public init(generation: UUID, operations: [ImageEditOperation]) { self.generation = generation; self.operations = operations }
}
public struct ImageEditDraftStamp: Equatable, Sendable {
    public let reference: ImageEditDraftRef
    public let revision: ImageEditDraftRevision
    public let generation: UUID
    public let previousSavepoint: ImageEditDraftSavepoint
    public init(reference: ImageEditDraftRef, revision: ImageEditDraftRevision, generation: UUID, previousSavepoint: ImageEditDraftSavepoint) {
        self.reference = reference; self.revision = revision; self.generation = generation; self.previousSavepoint = previousSavepoint
    }
}
public enum ImageEditDraftField: String, CaseIterable, Sendable {
    case rect, color, text, font, size, points, stroke, head, headWidth, format, copyName, jpegQuality, jpegBackground
}
/// 未append/可能尚不合法的控件原文也属于输入；存储不尝试解析、修剪或执行它。
public struct ImageEditDraftFields: Equatable, Sendable {
    public let values: [ImageEditDraftField: String]
    public init(_ values: [ImageEditDraftField: String]) { self.values = values }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.values.count == rhs.values.count && lhs.values.allSatisfy { key, value in
            rhs.values[key].map { value.utf8.elementsEqual($0.utf8) } ?? false
        }
    }
}
public struct ImageEditDraftCommand: Equatable, Sendable {
    public let text: String
    public let generation: UUID
    public init(text: String, generation: UUID) { self.text = text; self.generation = generation }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.generation == rhs.generation && lhs.text.utf8.elementsEqual(rhs.text.utf8) }
}
public struct ImageEditDraftHistory: Equatable, Sendable {
    public let publishedOperations: [ImageEditOperation]
    public let undoOperations: [[ImageEditOperation]]
    public let redoOperations: [[ImageEditOperation]]
    public init(publishedOperations: [ImageEditOperation], undoOperations: [[ImageEditOperation]], redoOperations: [[ImageEditOperation]]) {
        self.publishedOperations = publishedOperations; self.undoOperations = undoOperations; self.redoOperations = redoOperations
    }
}
public struct ImageEditDraftBody: Equatable, Sendable {
    public let baseline: ResourceSnapshot
    public let definition: ImageEditDefinition
    public let history: ImageEditDraftHistory
    public let generation: UUID
    /// 这是正式Resource输出的savepoint，不是草稿已耐久保存的回执。
    public let publishedGeneration: UUID
    public let fields: ImageEditDraftFields
    public let command: ImageEditDraftCommand?
    public init(baseline: ResourceSnapshot, definition: ImageEditDefinition, history: ImageEditDraftHistory,
                generation: UUID, publishedGeneration: UUID, fields: ImageEditDraftFields, command: ImageEditDraftCommand?) throws {
        guard baseline.metadata.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
        guard baseline.metadata.reference.object == definition.source.object else { throw ResourceValidation.invalidMetadata }
        for operations in [history.publishedOperations] + history.undoOperations + history.redoOperations {
            _ = try ImageEditDefinition(source: definition.source, originalSize: definition.originalSize, operations: operations)
        }
        self.baseline = baseline; self.definition = definition; self.history = history; self.generation = generation
        self.publishedGeneration = publishedGeneration; self.fields = fields; self.command = command
    }
}
public struct ImageEditDraftSnapshot: Equatable, Sendable {
    public let reference: ImageEditDraftRef
    public let revision: ImageEditDraftRevision
    public let body: ImageEditDraftBody
    public var stamp: ImageEditDraftStamp {
        .init(reference: reference, revision: revision, generation: body.generation,
            previousSavepoint: .init(generation: body.publishedGeneration, operations: body.history.publishedOperations))
    }
    public init(reference: ImageEditDraftRef, revision: ImageEditDraftRevision, body: ImageEditDraftBody) throws {
        guard reference.library == body.definition.source.object.library else { throw ResourceValidation.invalidMetadata }
        self.reference = reference; self.revision = revision; self.body = body
    }
}
public enum ImageEditDraftWriteOutcome: Equatable, Sendable {
    case saved(ImageEditDraftSnapshot)
    case unchanged(ImageEditDraftSnapshot)
    case conflict(ImageEditDraftSnapshot?)
    case rejected(CommitRejection)
    case indeterminate(ImageEditDraftStamp)
}
public struct ImageEditDraftRemoval: Equatable, Sendable {
    public let reference: ImageEditDraftRef
    public let expectedRevision: ImageEditDraftRevision
    public let revision: ImageEditDraftRevision
    public init(reference: ImageEditDraftRef, expectedRevision: ImageEditDraftRevision, revision: ImageEditDraftRevision) throws {
        guard expectedRevision != revision else { throw ResourceValidation.invalidMetadata }
        self.reference = reference; self.expectedRevision = expectedRevision; self.revision = revision
    }
}
public enum ImageEditDraftRemovalOutcome: Equatable, Sendable {
    case removed(ImageEditDraftRevision)
    case conflict(ImageEditDraftSnapshot?)
    case rejected(CommitRejection)
    case indeterminate(ImageEditDraftRevision)
}
public struct ImageEditDraftPage: Equatable, Sendable {
    public let items: [ImageEditDraftSnapshot]
    public let next: ImageEditDraftID?
    public init(items: [ImageEditDraftSnapshot], next: ImageEditDraftID?) { self.items = items; self.next = next }
}
/// 本机普通合成图片草稿；save回执只确认这一版draft，不代表Resource已发布。
public protocol ImageEditDraftPersistencePort: Sendable {
    func saveImageEditDraft(_ snapshot: ImageEditDraftSnapshot, expectedRevision: ImageEditDraftRevision?) throws -> ImageEditDraftWriteOutcome
    func readImageEditDraft(_ reference: ImageEditDraftRef) throws -> ImageEditDraftSnapshot?
    func listImageEditDrafts(limit: Int, after: ImageEditDraftID?) throws -> ImageEditDraftPage
    /// CAS弃稿保留无payload墓碑，阻止晚到旧create重建已明确放弃的输入；不删除正式输出journal。
    func removeImageEditDraft(_ request: ImageEditDraftRemoval) throws -> ImageEditDraftRemovalOutcome
}
