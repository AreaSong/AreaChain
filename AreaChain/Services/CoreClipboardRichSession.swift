import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation
import Observation

@MainActor enum CoreClipboardRichRequest {
    static func make(observation: ClipboardObservation, source: ResourceContentVersion, result: ClipboardRichResult,
                     title: String, at date: Date) throws -> ClipboardRichProposal {
        let object = ObjectRef(library: source.reference.object.library, object: .fresh()), instant = try Instant(date)
        let owner = DocumentOwner(object: object, kind: .record), sourceID = BodyBlockID.fresh()
        let relation = try RelationRef(id: .fresh(), source: .init(owner: object, position: .block(sourceID)), target: .fixed(source.reference))
        let original = try ContentBlock(id: sourceID, content: .reference(kind: .resource, relation: relation))
        let metadata = RecordMetadata(reference: .init(object: object, revision: .fresh()), title: title,
            day: try CoreRecordDates.day("", defaultAt: date, calendar: .current), createdAt: instant, modifiedAt: instant)
        let record = try RecordAggregateSnapshot(metadata: metadata,
            document: .init(owner: owner, revision: .fresh(), blocks: result.blocks + [original]))
        return try .init(observation: observation, source: source, result: result,
            request: .init(reference: .init(library: object.library, invocation: .fresh(), request: .fresh()), mutation: .create(record)))
    }
}

/// 原件、提案、接纳和Record分别以耐久事实推进；恢复只读/重放原请求，不再调用parser。
@MainActor @Observable final class CoreClipboardRichSession {
    typealias Decoder = @Sendable (Data, String) throws -> ClipboardRichResult
    private weak var clipboard: CoreClipboardSession?
    private var port: any ClipboardRichConversionPort
    private var resources: any ResourcePersistencePort
    private let decoder: Decoder
    private var failureKey = "clipboard.rich.uncertain"
    let library: LibraryID
    private let buffer: CoreCommandBuffer
    private(set) var rows: [ClipboardRichSnapshot] = []
    private(set) var pending: [CommitRequestRef: ClipboardRichProposal] = [:]
    private var durable: Set<CommitRequestRef> = []
    private var accepting: [CommitRequestRef: Set<String>] = [:]
    private var commands: [CommitRequestRef: CoreCommandSubmission] = [:]
    private(set) var verified: Set<CommitRequestRef> = []
    private(set) var next: CommitRequestRef?
    private(set) var work: Task<Void, Never>?
    private(set) var messageKey = "clipboard.rich.ready"
    var selections: [CommitRequestRef: Set<String>] = [:]
    var onFeedback: ((String) -> Void)?
    var onPublished: ((RecordAggregateSnapshot) -> Void)?
    var canClose: Bool {
        work == nil && pending.keys.allSatisfy { durable.contains($0) } && accepting.allSatisfy { ref, ids in
            rows.first(where: { $0.proposal.reference == ref })?.acceptedLossIDs == ids
        }
    }
    init(port: any ClipboardRichConversionPort, resources: any ResourcePersistencePort, clipboard: CoreClipboardSession, decoder: @escaping Decoder) {
        self.port = port; self.resources = resources; self.clipboard = clipboard; self.decoder = decoder
        library = clipboard.library; buffer = clipboard.commandBuffer
    }
    func replace(port: any ClipboardRichConversionPort, resources: any ResourcePersistencePort) throws {
        guard canClose else { throw CoreClipboardFailure.busy }
        self.port = port; self.resources = resources; verified = []
    }
    func convert(_ observation: UUID, title: String, command: CoreCommandSubmission? = nil) throws {
        guard let clipboard, !clipboard.isBusy,
              let source = clipboard.observations.first(where: { $0.id == observation }), CoreClipboardOriginalFormat.matches(source) else {
            throw CoreClipboardFailure.invalidTarget
        }
        let archived = try clipboard.retainOriginal(observation, name: title), date = Date()
        start(command: nil, failure: "clipboard.rich.archiveUncertain") {
            await clipboard.work?.value
            try await self.convertArchived(archived, title: title, at: date, command: command)
            return false
        }
    }
    func convertArchived(_ reference: CommitRequestRef, title: String, command: CoreCommandSubmission? = nil) throws {
        guard work == nil else { throw CoreClipboardFailure.busy }
        let date = Date()
        start(command: nil) { try await self.convertArchived(reference, title: title, at: date, command: command); return false }
    }
    private func convertArchived(_ ref: CommitRequestRef, title: String, at date: Date, command: CoreCommandSubmission?) async throws {
        guard let clipboard else { throw CoreClipboardFailure.invalidTarget }
        let archived = try await clipboard.sourceForConversion(ref)
        guard ["text/html", "application/rtf"].contains(archived.input.mediaType),
              case .create(let original) = archived.request.mutation else { throw CoreClipboardFailure.invalidTarget }
        failureKey = "clipboard.rich.originalOnly"
        let fixed = try clipboard.published(ref), resources = resources, decoder = decoder
        let read = try await Self.io { try resources.openResource(.fixed(fixed)) }
        guard read.content == original.content, read.snapshot.metadata.reference.object == fixed.object,
              read.content.digest == archived.input.observation.digest,
              let bytes = read.bytes, bytes.count == archived.input.observation.byteCount,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == read.content.digest else {
            throw CoreClipboardFailure.invalidTarget
        }
        let result = try await Self.io { try decoder(bytes, read.content.mediaType) }
        let proposal = try CoreClipboardRichRequest.make(observation: archived.input.observation, source: read.content,
            result: result, title: title, at: date)
        pending[proposal.reference] = proposal; commands[proposal.reference] = command; failureKey = "clipboard.rich.uncertain"
        _ = try await prepare(proposal.reference)
    }
    func reload(more: Bool = false, command: CoreCommandSubmission? = nil) throws {
        guard work == nil, !more || next != nil else { throw CoreClipboardFailure.busy }
        let port = port, cursor = more ? next : nil
        start(command: command) {
            let page = try await Self.io { try port.listClipboardRich(limit: 50, after: cursor) }
            guard page.items.count <= 50, Set(page.items.map(\.proposal.reference)).count == page.items.count else {
                throw CoreClipboardFailure.invalidTarget
            }
            if let next = page.next {
                guard next.library == self.library, page.items.count == 50, next == page.items.last?.proposal.reference else {
                    throw CoreClipboardFailure.invalidTarget
                }
            }
            try page.items.forEach { try self.validate($0, reference: $0.proposal.reference) }
            if more, page.items.contains(where: { row in self.rows.contains { $0.proposal.reference == row.proposal.reference } }) {
                throw CoreClipboardFailure.invalidTarget
            }
            self.verified.subtract(page.items.map(\.proposal.reference)); self.rows = more ? self.rows + page.items : page.items
            self.next = page.next; self.feedback("clipboard.rich.listed"); return true
        }
    }
    func accept(_ ref: CommitRequestRef, lossIDs: Set<String>, command: CoreCommandSubmission? = nil) throws {
        guard work == nil, let row = rows.first(where: { $0.proposal.reference == ref }) else { throw CoreClipboardFailure.invalidTarget }
        let value = try ClipboardRichAcceptance(proposal: row.proposal, lossIDs: lossIDs)
        accepting[ref] = value.lossIDs
        start(command: command) { try await self.acceptAndPublish(value) }
    }
    func recover(_ ref: CommitRequestRef, retry: Bool, command: CoreCommandSubmission? = nil) throws {
        guard work == nil, ref.library == library,
              pending[ref] != nil || rows.contains(where: { $0.proposal.reference == ref }) else { throw CoreClipboardFailure.invalidTarget }
        start(command: command) {
            let port = self.port
            if let row = try await Self.io({ try port.readClipboardRich(ref) }) {
                try self.validate(row, reference: ref); self.durable.insert(ref); self.upsert(row)
                if let outcome = try await Self.io({ try port.resolveClipboardRich(ref) }) { return try self.consume(outcome, reference: ref) }
                if retry {
                    if row.acceptedLossIDs != nil { return try await self.publish(ref) }
                    if let ids = self.accepting[ref] ?? (row.proposal.lossIDs.isEmpty && !row.proposal.isBlocked ? [] : nil) {
                        self.accepting[ref] = ids
                        return try await self.acceptAndPublish(.init(proposal: row.proposal, lossIDs: ids))
                    }
                }
                self.feedback(row.proposal.isBlocked ? "clipboard.rich.blocked" : "clipboard.rich.review"); return true
            }
            if retry, self.pending[ref] != nil { return try await self.prepare(ref) }
            self.feedback("clipboard.rich.uncertain"); return false
        }
    }
    func published(_ ref: CommitRequestRef) throws -> ObjectRef {
        guard verified.contains(ref), let row = rows.first(where: { $0.proposal.reference == ref }), let outcome = row.publication else {
            throw CoreClipboardFailure.invalidTarget
        }
        try validateOutcome(outcome, proposal: row.proposal)
        switch outcome {
        case .committed, .alreadyCommitted, .noChange: return row.proposal.record.metadata.reference.object
        default: throw CoreClipboardFailure.invalidTarget
        }
    }
    private func prepare(_ ref: CommitRequestRef) async throws -> Bool {
        guard let proposal = pending[ref] else { throw CoreClipboardFailure.invalidTarget }
        let port = port
        switch try await Self.io({ try port.prepareClipboardRich(proposal) }) {
        case .prepared(let row):
            try validate(row, reference: ref); durable.insert(ref); upsert(row)
            if let outcome = row.publication { return try consume(outcome, reference: ref) }
            if row.acceptedLossIDs != nil { return try await publish(ref) }
            if !proposal.isBlocked, proposal.lossIDs.isEmpty {
                accepting[ref] = []; return try await acceptAndPublish(.init(proposal: proposal, lossIDs: []))
            } else {
                if let command = commands.removeValue(forKey: ref) { buffer.acknowledge(command) }
                feedback(proposal.isBlocked ? "clipboard.rich.blocked" : "clipboard.rich.review"); return true
            }
        case .indeterminate(let returned):
            guard returned == ref else { throw CoreClipboardFailure.invalidTarget }; feedback("clipboard.rich.uncertain"); return false
        case .rejected:
            pending.removeValue(forKey: ref); accepting.removeValue(forKey: ref); commands.removeValue(forKey: ref)
            feedback("clipboard.rich.failed"); return false
        }
    }
    private func acceptAndPublish(_ value: ClipboardRichAcceptance) async throws -> Bool {
        let port = port, ref = value.proposal.reference
        switch try await Self.io({ try port.acceptClipboardRich(value) }) {
        case .prepared(let row):
            try validate(row, reference: ref)
            guard row.acceptedLossIDs == value.lossIDs else { throw CoreClipboardFailure.invalidTarget }
            durable.insert(ref); upsert(row); accepting.removeValue(forKey: ref); selections[ref] = value.lossIDs
            return try await publish(ref)
        case .indeterminate(let returned):
            guard returned == ref else { throw CoreClipboardFailure.invalidTarget }; feedback("clipboard.rich.uncertain")
        case .rejected:
            accepting.removeValue(forKey: ref); commands.removeValue(forKey: ref); feedback("clipboard.rich.failed")
        }
        return false
    }
    private func publish(_ ref: CommitRequestRef) async throws -> Bool {
        let port = port
        return try consume(await Self.io { try port.publishClipboardRich(ref) }, reference: ref)
    }
    private func consume(_ outcome: CommitOutcome<RecordAggregateSnapshot>, reference ref: CommitRequestRef) throws -> Bool {
        guard let row = rows.first(where: { $0.proposal.reference == ref }), row.acceptedLossIDs != nil else { throw CoreClipboardFailure.invalidTarget }
        try validateOutcome(outcome, proposal: row.proposal)
        switch outcome {
        case .committed(let receipt), .alreadyCommitted(let receipt): complete(row, outcome: outcome, record: receipt.output)
        case .noChange(let receipt): complete(row, outcome: outcome, record: receipt.output)
        case .indeterminate: feedback("clipboard.rich.uncertain"); return false
        case .rejected: feedback("clipboard.rich.failed"); return false
        }
        return true
    }
    private func complete(_ row: ClipboardRichSnapshot, outcome: CommitOutcome<RecordAggregateSnapshot>, record: RecordAggregateSnapshot) {
        guard let updated = try? ClipboardRichSnapshot(proposal: row.proposal, acceptedLossIDs: row.acceptedLossIDs, publication: outcome) else { return }
        upsert(updated); pending.removeValue(forKey: row.proposal.reference); verified.insert(row.proposal.reference)
        if let command = commands.removeValue(forKey: row.proposal.reference) { buffer.acknowledge(command) }
        feedback("clipboard.rich.saved"); onPublished?(record)
    }
    private func validate(_ row: ClipboardRichSnapshot, reference ref: CommitRequestRef) throws {
        guard ref.library == library, row.proposal.reference == ref, row.proposal.source.reference.object.library == library else {
            throw CoreClipboardFailure.invalidTarget
        }
        if let original = pending[ref], original != row.proposal { throw CoreClipboardFailure.invalidTarget }
        if let original = rows.first(where: { $0.proposal.reference == ref }) {
            guard original.proposal == row.proposal,
                  original.acceptedLossIDs == nil || row.acceptedLossIDs == original.acceptedLossIDs else {
                throw CoreClipboardFailure.invalidTarget
            }
        }
        if pending[ref] != nil, row.acceptedLossIDs != nil, accepting[ref] == nil,
           rows.first(where: { $0.proposal.reference == ref })?.acceptedLossIDs == nil { throw CoreClipboardFailure.invalidTarget }
        if let ids = accepting[ref], let actual = row.acceptedLossIDs, ids != actual { throw CoreClipboardFailure.invalidTarget }
        if let outcome = row.publication { try validateOutcome(outcome, proposal: row.proposal) }
    }
    private func validateOutcome(_ value: CommitOutcome<RecordAggregateSnapshot>, proposal: ClipboardRichProposal) throws {
        switch value {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == proposal.reference, receipt.output == proposal.record else { throw CoreClipboardFailure.invalidTarget }
        case .noChange(let receipt):
            guard receipt.request == proposal.reference, receipt.output == proposal.record else { throw CoreClipboardFailure.invalidTarget }
        case .indeterminate(let ref): guard ref == proposal.reference else { throw CoreClipboardFailure.invalidTarget }
        case .rejected: break
        }
    }
    private func upsert(_ row: ClipboardRichSnapshot) {
        if let index = rows.firstIndex(where: { $0.proposal.reference == row.proposal.reference }) { rows[index] = row }
        else { rows.insert(row, at: 0) }
    }
    private func start(command: CoreCommandSubmission?, failure: String = "clipboard.rich.uncertain",
                       body: @escaping @MainActor () async throws -> Bool) {
        failureKey = failure
        feedback("clipboard.rich.processing")
        work = Task {
            defer { self.work = nil }
            do { if try await body(), let command { self.buffer.acknowledge(command) } }
            catch { self.feedback(self.failureKey) }
        }
    }
    private func feedback(_ key: String) { messageKey = key; onFeedback?(key) }
    private nonisolated static func io<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try body() }.value
    }
}
