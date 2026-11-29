import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

/// 历史观测与正式映射分别持有；清历史只丢观测缓存，不删除受管资源或请求journal。
@MainActor @Observable final class CoreClipboardSession {
    private var port: any ClipboardRetentionPort
    let library: LibraryID
    let commandBuffer: CoreCommandBuffer
    private let reader: CoreClipboardObservationReader?
    var hasObservationSource: Bool { reader != nil }
    let records: CoreClipboardRecords?
    var files: CoreClipboardFilesSession?
    var rich: CoreClipboardRichSession?
    private(set) var isRetired = false
    private(set) var observations: [CoreClipboardSnapshot] = []
    private(set) var retentions: [ClipboardRetentionSnapshot] = []
    private(set) var next: CommitRequestRef?
    private(set) var verified: Set<CommitRequestRef> = []
    private(set) var pending: [CommitRequestRef: (ClipboardRetentionInput, CoreClipboardSnapshot)] = [:]
    private var durable: Set<CommitRequestRef> = []
    private(set) var work: Task<Void, Never>?
    private(set) var messageKey = "clipboard.retention.ready"
    var name = ""
    var onFeedback: ((String) -> Void)?
    var onPublished: ((ResourceSnapshot) -> Void)?
    var canClose: Bool { work == nil && records?.canClose != false && rich?.canClose != false &&
        files?.canClose != false && pending.keys.allSatisfy { durable.contains($0) } }
    var isBusy: Bool { work != nil || records?.work != nil || rich?.work != nil || files?.work != nil }
    init(port: any ClipboardRetentionPort, library: LibraryID, commandBuffer: CoreCommandBuffer, reader: CoreClipboardObservationReader?,
         records: CoreClipboardRecords? = nil) {
        self.port = port; self.library = library; self.commandBuffer = commandBuffer; self.reader = reader; self.records = records
        records?.onFeedback = { [weak self] key in self?.feedback(key) }
    }
    func retire() {
        isRetired = true
        files?.retire()
    }

    private func acceptObservation(_ value: CoreClipboardSnapshot, feedback key: String) throws {
        guard !isRetired else { throw CoreClipboardFailure.unavailable }
        observations.insert(value, at: 0)
        self.feedback(key)
    }

    func replacePort(_ port: any ClipboardRetentionPort) throws {
        guard !isRetired, canClose else { throw CoreClipboardFailure.busy }; self.port = port; verified = []
    }
    func observe(sample: Bool) throws {
        guard let reader else { throw CoreClipboardFailure.unavailable }
        guard !isRetired, !isBusy else { throw CoreClipboardFailure.busy }
        let value = try sample ? reader.sample() : reader.observe()
        try acceptObservation(value, feedback: "clipboard.retention.observed")
    }
    func observeText(sample: Bool) throws {
        guard let reader else { throw CoreClipboardFailure.unavailable }
        guard !isRetired, !isBusy else { throw CoreClipboardFailure.busy }
        let value = try sample ? reader.sampleText() : reader.observe(text: true)
        try acceptObservation(value, feedback: "clipboard.text.observed")
    }
    func observeOriginal(_ format: CoreClipboardOriginalFormat, sample: Bool) throws {
        guard let reader else { throw CoreClipboardFailure.unavailable }
        guard !isRetired, !isBusy else { throw CoreClipboardFailure.busy }
        let value = try sample ? reader.sampleOriginal(format) : reader.observeOriginal(format)
        try acceptObservation(value, feedback: "clipboard.original.observed")
    }
    func clearHistory() throws {
        guard !isRetired, canClose else { throw CoreClipboardFailure.busy }
        try files?.clearHistory(); observations = []; feedback("clipboard.retention.cleared")
    }
    @discardableResult func retain(_ id: UUID, name: String, command: CoreCommandSubmission? = nil) throws -> CommitRequestRef {
        guard !isRetired, !isBusy else { throw CoreClipboardFailure.busy }
        guard let snapshot = observations.first(where: { $0.id == id }), snapshot.mediaType == "image/png" else { throw CoreClipboardFailure.invalidTarget }
        return try retain(snapshot, name: name, command: command)
    }
    @discardableResult func retainOriginal(_ id: UUID, name: String, command: CoreCommandSubmission? = nil) throws -> CommitRequestRef {
        guard !isRetired, !isBusy else { throw CoreClipboardFailure.busy }
        guard let snapshot = observations.first(where: { $0.id == id }), CoreClipboardOriginalFormat.matches(snapshot) else {
            throw CoreClipboardFailure.invalidTarget
        }
        return try retain(snapshot, name: name, command: command)
    }
    private func retain(_ snapshot: CoreClipboardSnapshot, name: String, command: CoreCommandSubmission?) throws -> CommitRequestRef {
        let object = ObjectRef(library: library, object: .fresh()), now = try Instant(Date())
        let input = try ClipboardRetentionInput(reference: .init(library: library, invocation: .fresh(), request: .fresh()),
            observation: snapshot.observation,
            metadata: .init(reference: .init(object: object, revision: .fresh()), name: name, createdAt: now, modifiedAt: now),
            version: .init(object: object, contentRevision: .fresh()), filename: snapshot.filename, mediaType: snapshot.mediaType)
        pending[input.reference] = (input, snapshot)
        start(command: command) { try await self.prepareAndPublish(input.reference) }
        return input.reference
    }
    /// 转换先核对原件发布事实；不通过当前选择或重新读取系统剪贴板补造来源。
    func sourceForConversion(_ ref: CommitRequestRef) async throws -> ClipboardRetentionSnapshot {
        guard !isRetired, work == nil, ref.library == library else { throw CoreClipboardFailure.busy }
        let port = port
        guard let row = try await Self.io({ try port.readClipboardRetention(ref) }) else { throw CoreClipboardFailure.invalidTarget }
        try validate(row, reference: ref); upsert(row)
        guard let outcome = try await Self.io({ try port.resolveClipboardRetention(ref) }), consume(outcome, reference: ref),
              let confirmed = retentions.first(where: { $0.input.reference == ref }) else { throw CoreClipboardFailure.invalidTarget }
        _ = try published(ref); return confirmed
    }
    func reload(more: Bool = false, command: CoreCommandSubmission? = nil) throws {
        guard !isRetired, !isBusy, !more || next != nil else { throw CoreClipboardFailure.busy }
        let cursor = more ? next : nil, port = port
        start(command: command) {
            let page = try await Self.io { try port.listClipboardRetentions(observation: nil, limit: 50, after: cursor) }
            guard page.items.count <= 50, Set(page.items.map(\.input.reference)).count == page.items.count else { throw CoreClipboardFailure.invalidTarget }
            if let next = page.next {
                guard next.library == self.library, next == page.items.last?.input.reference, page.items.count == 50 else {
                    throw CoreClipboardFailure.invalidTarget
                }
            }
            try page.items.forEach { try self.validate($0, reference: $0.input.reference) }
            if more, page.items.contains(where: { incoming in self.retentions.contains { $0.input.reference == incoming.input.reference } }) {
                throw CoreClipboardFailure.invalidTarget
            }
            self.verified.subtract(page.items.map(\.input.reference))
            self.retentions = more ? self.retentions + page.items : page.items; self.next = page.next
            self.feedback("clipboard.retention.listed"); return true
        }
    }
    func recover(_ ref: CommitRequestRef, retry: Bool, command: CoreCommandSubmission? = nil) throws {
        guard !isRetired, !isBusy, ref.library == library else { throw CoreClipboardFailure.busy }
        guard pending[ref] != nil || retentions.contains(where: { $0.input.reference == ref }) else { throw CoreClipboardFailure.invalidTarget }
        start(command: command) {
            let port = self.port
            if let value = try await Self.io({ try port.readClipboardRetention(ref) }) {
                try self.validate(value, reference: ref)
                self.durable.insert(ref); self.upsert(value)
                let outcome = try await Self.io { try port.resolveClipboardRetention(ref) }
                if let outcome { return self.consume(outcome, reference: ref) }
                if retry { return try await self.publish(ref) }
                self.feedback("clipboard.retention.prepared"); return true
            }
            if retry, self.pending[ref] != nil { return try await self.prepareAndPublish(ref) }
            self.feedback("clipboard.retention.uncertain"); return false
        }
    }
    func published(_ ref: CommitRequestRef) throws -> ContentVersionRef {
        guard !isRetired, verified.contains(ref), let row = retentions.first(where: { $0.input.reference == ref }),
              let result = row.publication else { throw CoreClipboardFailure.invalidTarget }
        try validatePublication(result, row: row)
        switch result {
        case .committed(let receipt), .alreadyCommitted(let receipt): return receipt.output.content.reference
        case .noChange(let receipt): return receipt.output.content.reference
        default: throw CoreClipboardFailure.invalidTarget
        }
    }
    private func prepareAndPublish(_ ref: CommitRequestRef) async throws -> Bool {
        guard let (input, snapshot) = pending[ref] else { throw CoreClipboardFailure.invalidTarget }
        let port = port
        let result = try await Self.io { try port.prepareClipboardRetention(input, bytes: CoreClipboardBytes(data: snapshot.bytes)) }
        switch result {
        case .prepared(let value):
            try validate(value, reference: ref)
            durable.insert(ref); upsert(value); return try await publish(ref)
        case .indeterminate(let returned):
            guard returned == ref else { throw CoreClipboardFailure.invalidTarget }
            feedback("clipboard.retention.uncertain"); return false
        case .rejected: pending.removeValue(forKey: ref); feedback("clipboard.retention.failed"); return false
        }
    }
    private func publish(_ ref: CommitRequestRef) async throws -> Bool {
        let port = port
        return consume(try await Self.io { try port.publishClipboardRetention(ref) }, reference: ref)
    }
    private func consume(_ result: CommitOutcome<ResourceSnapshot>, reference: CommitRequestRef) -> Bool {
        switch result {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == reference else { feedback("clipboard.retention.uncertain"); return false }
            return saved(receipt.output, result: result, reference: reference)
        case .noChange(let receipt):
            guard receipt.request == reference else { feedback("clipboard.retention.uncertain"); return false }
            return saved(receipt.output, result: result, reference: reference)
        case .rejected: pending.removeValue(forKey: reference); feedback("clipboard.retention.failed"); return false
        case .indeterminate(let returned):
            guard returned == reference else { feedback("clipboard.retention.uncertain"); return false }
            feedback("clipboard.retention.uncertain"); return false
        }
    }
    private func saved(_ value: ResourceSnapshot, result: CommitOutcome<ResourceSnapshot>, reference: CommitRequestRef) -> Bool {
        guard let row = retentions.first(where: { $0.input.reference == reference }),
              case .create(let expected) = row.request.mutation, expected == value else { feedback("clipboard.retention.uncertain"); return false }
        do { upsert(try .init(input: row.input, request: row.request, publication: result)) }
        catch { feedback("clipboard.retention.uncertain"); return false }
        verified.insert(reference); pending.removeValue(forKey: reference)
        feedback("clipboard.retention.saved"); onPublished?(value); return true
    }
    private func validate(_ value: ClipboardRetentionSnapshot, reference: CommitRequestRef) throws {
        guard reference.library == library, value.input.reference == reference, value.request.reference == reference,
              value.input.version.object.library == library else { throw CoreClipboardFailure.invalidTarget }
        if let result = value.publication { try validatePublication(result, row: value) }
        if let original = pending[reference], original.0 != value.input { throw CoreClipboardFailure.invalidTarget }
        if let original = retentions.first(where: { $0.input.reference == reference }),
           original.input != value.input || original.request != value.request { throw CoreClipboardFailure.invalidTarget }
    }
    private func validatePublication(_ result: CommitOutcome<ResourceSnapshot>, row: ClipboardRetentionSnapshot) throws {
        guard case .create(let expected) = row.request.mutation else { throw CoreClipboardFailure.invalidTarget }
        switch result {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == row.input.reference, receipt.output == expected else { throw CoreClipboardFailure.invalidTarget }
        case .noChange(let receipt):
            guard receipt.request == row.input.reference, receipt.output == expected else { throw CoreClipboardFailure.invalidTarget }
        case .indeterminate(let reference):
            guard reference == row.input.reference else { throw CoreClipboardFailure.invalidTarget }
        case .rejected: break
        }
    }
    private func upsert(_ value: ClipboardRetentionSnapshot) {
        if let index = retentions.firstIndex(where: { $0.input.reference == value.input.reference }) { retentions[index] = value }
        else { retentions.insert(value, at: 0) }
    }
    private func start(command: CoreCommandSubmission?, body: @escaping @MainActor () async throws -> Bool) {
        work = Task {
            defer { self.work = nil }
            do { if try await body(), let command { self.commandBuffer.acknowledge(command) } }
            catch { self.feedback("clipboard.retention.uncertain") }
        }
        feedback("clipboard.retention.processing")
    }
    private func feedback(_ key: String) { messageKey = key; onFeedback?(key) }
    private nonisolated static func io<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try body() }.value
    }
}
