import CoreContracts
import Domain
import Foundation

/// 原件必须已经发布；完整提案及目标请求不可因后来选择、重试或源current变化而重算。
public struct ClipboardRichProposal: Equatable, Sendable {
    public let observation: ClipboardObservation
    public let source: ResourceContentVersion
    public let result: ClipboardRichResult
    public let request: LocalRecordRequest
    public var reference: CommitRequestRef { request.reference }
    public var record: RecordAggregateSnapshot {
        guard case .create(let value) = request.mutation else { preconditionFailure("Validated record creation") }; return value
    }
    public init(observation: ClipboardObservation, source: ResourceContentVersion, result: ClipboardRichResult,
                request: LocalRecordRequest) throws {
        guard (source.mediaType == "text/html" && observation.representation == "public.html") ||
               (source.mediaType == "application/rtf" && observation.representation == "public.rtf"), source.digest == observation.digest,
              source.byteCount == observation.byteCount, source.reference.object.library == request.reference.library,
              case .create(let record) = request.mutation, record.metadata.protection == .ordinary,
              record.metadata.reference.object.library == request.reference.library,
              record.document.blocks.count == result.blocks.count + 1,
              Array(record.document.blocks.dropLast()) == result.blocks,
              let last = record.document.blocks.last, case .reference(.resource, let relation) = last.content,
              relation.target == .fixed(source.reference) else { throw ResourceValidation.invalidMetadata }
        self.observation = observation; self.source = source; self.result = result; self.request = request
    }
    public var lossIDs: Set<String> { Set(result.issues.filter { !$0.blocking }.map(\.id)) }
    public var isBlocked: Bool { result.issues.contains(where: \.blocking) }
}
public struct ClipboardRichAcceptance: Equatable, Sendable {
    public let proposal: ClipboardRichProposal
    public let lossIDs: Set<String>
    public init(proposal: ClipboardRichProposal, lossIDs: Set<String>) throws {
        guard !proposal.isBlocked, lossIDs.allSatisfy(ClipboardRichIssue.validID), proposal.lossIDs == lossIDs else { throw ResourceValidation.invalidMetadata }
        self.proposal = proposal; self.lossIDs = lossIDs
    }
}
public struct ClipboardRichSnapshot: Equatable, Sendable {
    public let proposal: ClipboardRichProposal
    public let acceptedLossIDs: Set<String>?
    public let publication: CommitOutcome<RecordAggregateSnapshot>?
    public init(proposal: ClipboardRichProposal, acceptedLossIDs: Set<String>? = nil,
                publication: CommitOutcome<RecordAggregateSnapshot>? = nil) throws {
        if let acceptedLossIDs { _ = try ClipboardRichAcceptance(proposal: proposal, lossIDs: acceptedLossIDs) }
        guard publication == nil || acceptedLossIDs != nil else { throw ResourceValidation.invalidMetadata }
        self.proposal = proposal; self.acceptedLossIDs = acceptedLossIDs; self.publication = publication
    }
}
public enum ClipboardRichPreparation: Equatable, Sendable {
    case prepared(ClipboardRichSnapshot)
    case indeterminate(CommitRequestRef)
    case rejected(CommitRejection)
}
public struct ClipboardRichPage: Equatable, Sendable {
    public let items: [ClipboardRichSnapshot]
    public let next: CommitRequestRef?
    public init(items: [ClipboardRichSnapshot], next: CommitRequestRef?) { self.items = items; self.next = next }
}
public protocol ClipboardRichConversionPort: Sendable {
    func prepareClipboardRich(_ proposal: ClipboardRichProposal) throws -> ClipboardRichPreparation
    func acceptClipboardRich(_ acceptance: ClipboardRichAcceptance) throws -> ClipboardRichPreparation
    func readClipboardRich(_ reference: CommitRequestRef) throws -> ClipboardRichSnapshot?
    func listClipboardRich(limit: Int, after: CommitRequestRef?) throws -> ClipboardRichPage
    func publishClipboardRich(_ reference: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>
    func resolveClipboardRich(_ reference: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>?
}
