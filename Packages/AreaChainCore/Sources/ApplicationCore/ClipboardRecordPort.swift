import CoreContracts
import Domain
import Foundation

/// 原始UTF8观测与字面正文分别保存；未来富格式转换不能覆盖这里的来源字节。
public struct ClipboardRecordInput: Equatable, Sendable {
    public let observation: ClipboardObservation
    public let sourceBytes: Data
    public let request: LocalRecordRequest
    public var reference: CommitRequestRef { request.reference }
    public var text: String { String(data: sourceBytes, encoding: .utf8)! }
    public var record: RecordAggregateSnapshot {
        guard case .create(let value) = request.mutation else { preconditionFailure("Validated record creation") }; return value
    }
    public init(observation: ClipboardObservation, sourceBytes: Data, request: LocalRecordRequest) throws {
        guard observation.representation == "public.utf8-plain-text", sourceBytes.count == observation.byteCount,
              sourceBytes.count <= ResourceStageInput.maximumInlineByteCount,
              let text = String(data: sourceBytes, encoding: .utf8), Data(text.utf8) == sourceBytes,
              case .create(let record) = request.mutation, record.metadata.protection == .ordinary,
              record.metadata.reference.object.library == request.reference.library,
              record.document.blocks.count == 1, let block = record.document.blocks.first,
              case .paragraph(let body) = block.content, body.utf8.elementsEqual(text.utf8) else {
            throw RecordValidation.invalidOwner
        }
        self.observation = observation; self.sourceBytes = sourceBytes; self.request = request
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.observation == rhs.observation && lhs.sourceBytes == rhs.sourceBytes && lhs.request == rhs.request
    }
}
public struct ClipboardRecordSnapshot: Equatable, Sendable {
    public let input: ClipboardRecordInput
    public let publication: CommitOutcome<RecordAggregateSnapshot>?
    public init(input: ClipboardRecordInput, publication: CommitOutcome<RecordAggregateSnapshot>? = nil) {
        self.input = input; self.publication = publication
    }
}
public enum ClipboardRecordPreparation: Equatable, Sendable {
    case prepared(ClipboardRecordSnapshot)
    case indeterminate(CommitRequestRef)
    case rejected(CommitRejection)
}
public struct ClipboardRecordPage: Equatable, Sendable {
    public let items: [ClipboardRecordSnapshot]
    public let next: CommitRequestRef?
    public init(items: [ClipboardRecordSnapshot], next: CommitRequestRef?) { self.items = items; self.next = next }
}
/// 只耐久绑定完整Record创建请求；正文发布仍复用Record聚合和全局请求账本。
public protocol ClipboardRecordPort: Sendable {
    func prepareClipboardRecord(_ input: ClipboardRecordInput) throws -> ClipboardRecordPreparation
    func readClipboardRecord(_ reference: CommitRequestRef) throws -> ClipboardRecordSnapshot?
    func listClipboardRecords(limit: Int, after: CommitRequestRef?) throws -> ClipboardRecordPage
    func publishClipboardRecord(_ reference: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>
    func resolveClipboardRecord(_ reference: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>?
}
