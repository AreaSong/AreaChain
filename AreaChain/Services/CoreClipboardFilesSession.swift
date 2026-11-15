import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

/// 批次只保存来源和原child请求；成功成果来自原Resource回执，失败不会回滚已发布成员。
@MainActor @Observable final class CoreClipboardFilesSession {
    private var port: any FileImportBatchPort
    let reader: CoreClipboardFilesReader
    let library: LibraryID
    private let buffer: CoreCommandBuffer
    private(set) var observations: [CoreFileImportObservation] = []
    private(set) var rows: [FileImportBatchSnapshot] = []
    private(set) var pending: [FileImportBatchRef: FileImportBatchInput] = [:]
    private var durable: Set<FileImportBatchRef> = []
    private var commands: [FileImportBatchRef: CoreCommandSubmission] = [:]
    private(set) var verified: Set<CommitRequestRef> = []
    private var confirmed: [FileImportBatchRef: FileImportBatchInput] = [:]
    private(set) var next: UUID?
    private(set) var work: Task<Void, Never>?
    private(set) var observing = false
    var canCancelObservation: Bool { observing && work != nil }
    private(set) var messageKey = "clipboard.files.ready"
    var onFeedback: ((String) -> Void)?
    var onPublished: ((ResourceSnapshot) -> Void)?
    var canClose: Bool { work == nil && pending.keys.allSatisfy { durable.contains($0) } }
    init(port: any FileImportBatchPort, library: LibraryID, commandBuffer: CoreCommandBuffer, reader: CoreClipboardFilesReader) {
        self.port = port; self.library = library; buffer = commandBuffer; self.reader = reader
    }
    func replacePort(_ port: any FileImportBatchPort) throws {
        guard canClose else { throw CoreClipboardFailure.busy }; self.port = port; verified = []
    }
    func observe(sample: Bool, command: CoreCommandSubmission? = nil) throws {
        guard work == nil else { throw CoreClipboardFailure.busy }
        observing = true
        start(command: command) {
            let value = try await (sample ? self.reader.sample() : self.reader.observe())
            try Task.checkCancellation()
            guard value.input.reference.library == self.library else { throw CoreClipboardFailure.invalidTarget }
            self.observations.insert(value, at: 0); self.feedback("clipboard.files.observed"); return true
        }
    }
    func cancelObservation(command: CoreCommandSubmission? = nil) throws {
        guard canCancelObservation else { throw CoreClipboardFailure.invalidTarget }
        work?.cancel(); feedback("clipboard.files.cancelled")
        if let command { buffer.acknowledge(command) }
    }
    func clearHistory() throws {
        guard canClose else { throw CoreClipboardFailure.busy }; observations = []
    }
    @discardableResult func retain(_ observation: UUID, command: CoreCommandSubmission? = nil) throws -> FileImportBatchRef {
        guard work == nil else { throw CoreClipboardFailure.busy }
        guard let value = observations.first(where: { $0.input.observation == observation }) else { throw CoreClipboardFailure.invalidTarget }
        let input = try value.executionInput(); pending[input.reference] = input; commands[input.reference] = command
        start(command: nil) { try await self.prepare(input) }; return input.reference
    }
    func reload(more: Bool = false, command: CoreCommandSubmission? = nil) throws {
        guard work == nil, !more || next != nil else { throw CoreClipboardFailure.busy }
        let cursor = more ? next : nil, port = port
        start(command: command) {
            let page = try await Self.io { try port.listFileImportBatches(limit: 50, after: cursor) }
            guard page.items.count <= 50, Set(page.items.map(\.input.reference)).count == page.items.count else {
                throw CoreClipboardFailure.invalidTarget
            }
            if let next = page.next {
                guard page.items.count == 50, next == page.items.last?.input.reference.batch, next != cursor else { throw CoreClipboardFailure.invalidTarget }
            }
            var previous = cursor?.uuidString ?? ""
            for row in page.items {
                let key = row.input.reference.batch.uuidString
                guard key > previous else { throw CoreClipboardFailure.invalidTarget }; previous = key
                try self.validate(row, reference: row.input.reference)
            }
            if more, page.items.contains(where: { incoming in self.rows.contains { $0.input.reference == incoming.input.reference } }) {
                throw CoreClipboardFailure.invalidTarget
            }
            self.verified.subtract(page.items.flatMap { $0.input.members.map(\.request.reference) })
            self.rows = more ? self.rows + page.items : page.items; self.next = page.next
            self.feedback("clipboard.files.listed"); return true
        }
    }
    func recover(_ ref: FileImportBatchRef, retry: Bool, command: CoreCommandSubmission? = nil) throws {
        guard work == nil, ref.library == library else { throw CoreClipboardFailure.busy }
        guard pending[ref] != nil || rows.contains(where: { $0.input.reference == ref }) else { throw CoreClipboardFailure.invalidTarget }
        start(command: command) {
            let port = self.port
            if let row = try await Self.io({ try port.readFileImportBatch(ref) }) {
                try self.validate(row, reference: ref); self.durable.insert(ref); self.upsert(row)
                return try await self.advance(ref, retry: retry)
            }
            if retry, let input = self.pending[ref] { return try await self.prepare(input) }
            self.feedback("clipboard.files.uncertain"); return false
        }
    }
    func published(_ ref: FileImportBatchRef, member: UUID) throws -> ContentVersionRef {
        guard let row = rows.first(where: { $0.input.reference == ref }), let item = row.items.first(where: { $0.member.id == member }),
              confirmed[ref] == row.input, verified.contains(item.member.request.reference), let result = item.outcome else {
            throw CoreClipboardFailure.invalidTarget
        }
        try validateOutcome(result, member: item.member)
        guard Self.saved(result) else { throw CoreClipboardFailure.invalidTarget }; return item.member.resource.content.reference
    }
    private func prepare(_ input: FileImportBatchInput) async throws -> Bool {
        let port = port
        switch try await Self.io({ try port.prepareFileImportBatch(input) }) {
        case .prepared(let row):
            try validate(row, reference: input.reference); durable.insert(input.reference); upsert(row)
            return try await advance(input.reference, retry: true)
        case .indeterminate(let ref):
            guard ref == input.reference else { throw CoreClipboardFailure.invalidTarget }; feedback("clipboard.files.uncertain"); return false
        case .rejected:
            pending.removeValue(forKey: input.reference); commands.removeValue(forKey: input.reference)
            feedback("clipboard.files.stopped"); return false
        }
    }
    private func advance(_ ref: FileImportBatchRef, retry: Bool) async throws -> Bool {
        guard let row = rows.first(where: { $0.input.reference == ref }) else { throw CoreClipboardFailure.invalidTarget }
        let port = port
        for member in row.input.members {
            if let result = try await Self.io({ try port.resolveFileImportMember(ref, member: member.id) }) {
                guard try consume(result, member: member, batch: ref) else { return false }; continue
            }
            guard !knownPublished(ref, member: member.id) else { throw CoreClipboardFailure.invalidTarget }
            guard retry else { feedback("clipboard.files.prepared"); return true }
            var preparation = try await Self.io { try port.prepareFileImportMember(ref, member: member.id, source: nil) }
            if case .needsSource = preparation {
                let reader = reader
                let source = try await Self.io { try reader.source(for: member) }; defer { source.close() }
                preparation = try await Self.io { try port.prepareFileImportMember(ref, member: member.id, source: source) }
            }
            switch preparation {
            case .ready(let request):
                guard request == member.request else { throw CoreClipboardFailure.invalidTarget }
                guard try consume(await Self.io { try port.publishFileImportMember(ref, member: member.id) }, member: member, batch: ref) else { return false }
            case .published(let result): guard try consume(result, member: member, batch: ref) else { return false }
            case .indeterminate(let returned):
                guard returned == member.request.reference else { throw CoreClipboardFailure.invalidTarget }
                feedback("clipboard.files.uncertain"); return false
            case .needsSource, .rejected: feedback("clipboard.files.stopped"); return false
            }
        }
        pending.removeValue(forKey: ref)
        if let command = commands.removeValue(forKey: ref) { buffer.acknowledge(command) }
        feedback("clipboard.files.saved"); return true
    }
    private func consume(_ result: CommitOutcome<ResourceSnapshot>, member: FileImportMember, batch: FileImportBatchRef) throws -> Bool {
        try validateOutcome(result, member: member)
        guard Self.saved(result) else {
            feedback(Self.unknown(result) ? "clipboard.files.uncertain" : "clipboard.files.stopped"); return false
        }
        guard let index = rows.firstIndex(where: { $0.input.reference == batch }) else { throw CoreClipboardFailure.invalidTarget }
        let row = rows[index]
        rows[index] = try .init(input: row.input, items: row.items.map { .init(member: $0.member, outcome: $0.member.id == member.id ? result : $0.outcome) })
        confirmed[batch] = row.input; verified.insert(member.request.reference); onPublished?(member.resource); return true
    }
    private func validate(_ row: FileImportBatchSnapshot, reference: FileImportBatchRef) throws {
        guard reference.library == library, row.input.reference == reference, row.items.map(\.member) == row.input.members else {
            throw CoreClipboardFailure.invalidTarget
        }
        if let old = confirmed[reference], old != row.input { throw CoreClipboardFailure.invalidTarget }
        if let old = pending[reference], old != row.input { throw CoreClipboardFailure.invalidTarget }
        if let old = rows.first(where: { $0.input.reference == reference }), old.input != row.input { throw CoreClipboardFailure.invalidTarget }
        var unfinished = false
        for item in row.items {
            if let result = item.outcome {
                try validateOutcome(result, member: item.member)
                guard !unfinished, Self.saved(result) else { throw CoreClipboardFailure.invalidTarget }
            } else { unfinished = true }
            if knownPublished(reference, member: item.member.id), item.outcome == nil { throw CoreClipboardFailure.invalidTarget }
        }
    }
    private func validateOutcome(_ result: CommitOutcome<ResourceSnapshot>, member: FileImportMember) throws {
        switch result {
        case .committed(let receipt), .alreadyCommitted(let receipt):
            guard receipt.request == member.request.reference, receipt.output == member.resource else { throw CoreClipboardFailure.invalidTarget }
        case .noChange: throw CoreClipboardFailure.invalidTarget
        case .indeterminate(let ref): guard ref == member.request.reference else { throw CoreClipboardFailure.invalidTarget }
        case .rejected: break
        }
    }
    private func knownPublished(_ ref: FileImportBatchRef, member: UUID) -> Bool {
        rows.first(where: { $0.input.reference == ref })?.items.first(where: { $0.member.id == member })?.outcome.map(Self.saved) == true
    }
    private static func saved(_ result: CommitOutcome<ResourceSnapshot>) -> Bool {
        switch result {
        case .committed, .alreadyCommitted: true
        default: false
        }
    }
    private static func unknown(_ result: CommitOutcome<ResourceSnapshot>) -> Bool {
        if case .indeterminate = result { return true }; return false
    }
    private func upsert(_ row: FileImportBatchSnapshot) {
        if let index = rows.firstIndex(where: { $0.input.reference == row.input.reference }) { rows[index] = row } else { rows.insert(row, at: 0) }
    }
    private func start(command: CoreCommandSubmission?, body: @escaping @MainActor () async throws -> Bool) {
        feedback("clipboard.files.processing")
        work = Task {
            defer { self.work = nil; self.observing = false }
            do { if try await body(), let command { self.buffer.acknowledge(command) } }
            catch is CancellationError { self.feedback("clipboard.files.cancelled") }
            catch { self.feedback("clipboard.files.uncertain") }
        }
    }
    private func feedback(_ key: String) { messageKey = key; onFeedback?(key) }
    private nonisolated static func io<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try body() }.value
    }
}
