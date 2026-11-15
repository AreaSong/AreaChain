import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation
import Observation

/// 观测原文和目标创建请求在首次保存时冻结；记录编辑、重试与清历史不会回写来源。
@MainActor @Observable final class CoreClipboardRecords {
    private var port: any ClipboardRecordPort
    let library: LibraryID
    private let buffer: CoreCommandBuffer
    private(set) var rows: [ClipboardRecordSnapshot] = []
    private(set) var pending: [CommitRequestRef: ClipboardRecordInput] = [:]
    private var durable: Set<CommitRequestRef> = []
    private var commands: [CommitRequestRef: CoreCommandSubmission] = [:]
    private(set) var verified: Set<CommitRequestRef> = []
    private(set) var next: CommitRequestRef?
    private(set) var work: Task<Void, Never>?
    private(set) var messageKey = "clipboard.text.ready"
    var onFeedback: ((String) -> Void)?
    var onPublished: ((RecordAggregateSnapshot) -> Void)?
    var canClose: Bool { work == nil && pending.keys.allSatisfy { durable.contains($0) } }
    init(port: any ClipboardRecordPort, library: LibraryID, commandBuffer: CoreCommandBuffer) {
        self.port = port; self.library = library; buffer = commandBuffer
    }
    func replacePort(_ port: any ClipboardRecordPort) throws {
        guard canClose else { throw CoreClipboardFailure.busy }; self.port = port; verified = []
    }
    @discardableResult func retain(_ snapshot: CoreClipboardSnapshot, title: String, now: Date = .now,
                                  calendar: Calendar = .current, command: CoreCommandSubmission? = nil) throws -> CommitRequestRef {
        guard work == nil else { throw CoreClipboardFailure.busy }
        guard let text = snapshot.text else { throw CoreClipboardFailure.unsupported }
        let draft = try CoreRecordCreateDraft(library: library); draft.title = title
        try draft.document.stage(CorePlainTextDocumentInput.edits(text, in: draft.document.document))
        let mutation = try CoreRecordRequests.create(draft, submission: draft.document.prepareSubmission(), at: now, calendar: calendar)
        let ref = CommitRequestRef(library: library, invocation: .fresh(), request: .fresh())
        let input = try ClipboardRecordInput(observation: snapshot.observation, sourceBytes: snapshot.bytes, request: .init(reference: ref, mutation: mutation))
        pending[ref] = input; commands[ref] = command
        start(command: nil) { try await self.prepareAndPublish(ref) }; return ref
    }
    func reload(more: Bool = false, command: CoreCommandSubmission? = nil) throws {
        guard work == nil, !more || next != nil else { throw CoreClipboardFailure.busy }
        let port = port, cursor = more ? next : nil
        start(command: command) {
            let page = try await Self.io { try port.listClipboardRecords(limit: 50, after: cursor) }
            guard page.items.count <= 50, Set(page.items.map(\.input.reference)).count == page.items.count else { throw CoreClipboardFailure.invalidTarget }
            if let next = page.next {
                guard next.library == self.library, page.items.count == 50, next == page.items.last?.input.reference else {
                    throw CoreClipboardFailure.invalidTarget
                }
            }
            try page.items.forEach { try self.validate($0, reference: $0.input.reference) }
            if more, page.items.contains(where: { value in self.rows.contains { $0.input.reference == value.input.reference } }) {
                throw CoreClipboardFailure.invalidTarget
            }
            self.verified.subtract(page.items.map(\.input.reference)); self.rows = more ? self.rows + page.items : page.items
            self.next = page.next; self.feedback("clipboard.retention.listed"); return true
        }
    }
    func recover(_ ref: CommitRequestRef, retry: Bool, command: CoreCommandSubmission? = nil) throws {
        guard work == nil, ref.library == library else { throw CoreClipboardFailure.busy }
        guard pending[ref] != nil || rows.contains(where: { $0.input.reference == ref }) else { throw CoreClipboardFailure.invalidTarget }
        start(command: command) {
            let port = self.port
            if let row = try await Self.io({ try port.readClipboardRecord(ref) }) {
                try self.validate(row, reference: ref); self.durable.insert(ref); self.upsert(row)
                if let result = try await Self.io({ try port.resolveClipboardRecord(ref) }) { return try self.consume(result, reference: ref) }
                if retry { return try await self.publish(ref) }
                self.feedback("clipboard.retention.prepared"); return true
            }
            if retry, self.pending[ref] != nil { return try await self.prepareAndPublish(ref) }
            self.feedback("clipboard.retention.uncertain"); return false
        }
    }
    func published(_ ref: CommitRequestRef) throws -> ObjectRef {
        guard verified.contains(ref), let row = rows.first(where: { $0.input.reference == ref }), let outcome = row.publication else {
            throw CoreClipboardFailure.invalidTarget
        }
        try validateOutcome(outcome, input: row.input)
        switch outcome {
        case .committed, .alreadyCommitted, .noChange: return row.input.record.metadata.reference.object
        default: throw CoreClipboardFailure.invalidTarget
        }
    }
    private func prepareAndPublish(_ ref: CommitRequestRef) async throws -> Bool {
        guard let input = pending[ref] else { throw CoreClipboardFailure.invalidTarget }
        let port = port
        switch try await Self.io({ try port.prepareClipboardRecord(input) }) {
        case .prepared(let row):
            try validate(row, reference: ref); durable.insert(ref); upsert(row); return try await publish(ref)
        case .indeterminate(let returned):
            guard returned == ref else { throw CoreClipboardFailure.invalidTarget }
            feedback("clipboard.retention.uncertain"); return false
        case .rejected: pending.removeValue(forKey: ref); commands.removeValue(forKey: ref); feedback("clipboard.retention.failed"); return false
        }
    }
    private func publish(_ ref: CommitRequestRef) async throws -> Bool {
        let port = port
        return try consume(await Self.io { try port.publishClipboardRecord(ref) }, reference: ref)
    }
    private func consume(_ result: CommitOutcome<RecordAggregateSnapshot>, reference: CommitRequestRef) throws -> Bool {
        guard let row = rows.first(where: { $0.input.reference == reference }) else { throw CoreClipboardFailure.invalidTarget }
        try validateOutcome(result, input: row.input)
        switch result {
        case .committed(let receipt), .alreadyCommitted(let receipt): complete(row.input, result: result, record: receipt.output)
        case .noChange(let receipt): complete(row.input, result: result, record: receipt.output)
        case .indeterminate: feedback("clipboard.retention.uncertain"); return false
        case .rejected: pending.removeValue(forKey: reference); commands.removeValue(forKey: reference); feedback("clipboard.retention.failed"); return false
        }
        return true
    }
    private func complete(_ input: ClipboardRecordInput, result: CommitOutcome<RecordAggregateSnapshot>, record: RecordAggregateSnapshot) {
        upsert(.init(input: input, publication: result)); verified.insert(input.reference); pending.removeValue(forKey: input.reference)
        if let command = commands.removeValue(forKey: input.reference) { buffer.acknowledge(command) }
        feedback("clipboard.text.saved"); onPublished?(record)
    }
    private func validate(_ row: ClipboardRecordSnapshot, reference: CommitRequestRef) throws {
        guard reference.library == library, row.input.reference == reference,
              SHA256.hash(data: row.input.sourceBytes).map({ String(format: "%02x", $0) }).joined() == row.input.observation.digest else {
            throw CoreClipboardFailure.invalidTarget
        }
        if let old = pending[reference], old != row.input { throw CoreClipboardFailure.invalidTarget }
        if let old = rows.first(where: { $0.input.reference == reference }), old.input != row.input { throw CoreClipboardFailure.invalidTarget }
        if let result = row.publication { try validateOutcome(result, input: row.input) }
    }
    private func validateOutcome(_ result: CommitOutcome<RecordAggregateSnapshot>, input: ClipboardRecordInput) throws {
        switch result {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == input.reference, receipt.output == input.record else { throw CoreClipboardFailure.invalidTarget }
        case .noChange(let receipt):
            guard receipt.request == input.reference, receipt.output == input.record else { throw CoreClipboardFailure.invalidTarget }
        case .indeterminate(let ref): guard ref == input.reference else { throw CoreClipboardFailure.invalidTarget }
        case .rejected: break
        }
    }
    private func upsert(_ row: ClipboardRecordSnapshot) {
        if let index = rows.firstIndex(where: { $0.input.reference == row.input.reference }) { rows[index] = row }
        else { rows.insert(row, at: 0) }
    }
    private func start(command: CoreCommandSubmission?, body: @escaping @MainActor () async throws -> Bool) {
        feedback("clipboard.retention.processing")
        work = Task {
            defer { self.work = nil }
            do { if try await body(), let command { self.buffer.acknowledge(command) } }
            catch { self.feedback("clipboard.retention.uncertain") }
        }
    }
    private func feedback(_ key: String) { messageKey = key; onFeedback?(key) }
    private nonisolated static func io<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try body() }.value
    }
}
