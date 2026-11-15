import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
@testable import AreaChain

final class CoreClipboardFaultPort: ClipboardRetentionPort, @unchecked Sendable {
    enum Mode: Sendable, Equatable {
        case wrongPagePublication, duplicatePage, foreignCursor, normal, failPublish,
            wrongPreparedRef, wrongPreparedHeader, wrongReadHeader, losePrepareReply, wrongReceiptContent, wrongReceiptRef
    }
    private let store: TemporaryTaskStore
    private let lock = NSLock()
    private var mode: Mode = .normal
    private var calls = 0
    init(_ store: TemporaryTaskStore) { self.store = store }
    func setMode(_ mode: Mode) { lock.withLock { self.mode = mode } }
    var publishCalls: Int { lock.withLock { calls } }
    private var currentMode: Mode { lock.withLock { mode } }
    func prepareClipboardRetention(_ input: ClipboardRetentionInput, bytes: any ResourceByteSource) throws -> ClipboardRetentionPreparation {
        let result = try store.prepareClipboardRetention(input, bytes: bytes)
        guard case .prepared(let value) = result else { return result }
        switch currentMode {
        case .wrongPreparedRef: return try .prepared(altered(value, wrongReference: true))
        case .wrongPreparedHeader: return try .prepared(altered(value, wrongReference: false))
        case .losePrepareReply: throw TaskPersistenceError.unavailable
        default: return result
        }
    }
    func readClipboardRetention(_ reference: CommitRequestRef) throws -> ClipboardRetentionSnapshot? {
        guard let value = try store.readClipboardRetention(reference) else { return nil }
        return currentMode == .wrongReadHeader ? try altered(value, wrongReference: false) : value
    }
    func listClipboardRetentions(observation: UUID?, limit: Int, after: CommitRequestRef?) throws -> ClipboardRetentionPage {
        let page = try store.listClipboardRetentions(observation: observation, limit: limit, after: after)
        switch currentMode {
        case .duplicatePage:
            return .init(items: page.items + page.items, next: page.next)
        case .foreignCursor:
            return .init(items: page.items, next: .init(library: .fresh(), invocation: .fresh(), request: .fresh()))
        case .wrongPagePublication:
            guard let row = page.items.first, case .create(let original) = row.request.mutation else { return page }
            let old = original.content
            let content = try ResourceContentVersion(reference: old.reference, filename: old.filename, mediaType: old.mediaType,
                byteCount: old.byteCount, digest: String(repeating: "0", count: 64))
            let bad = try ClipboardRetentionSnapshot(input: row.input, request: row.request,
                publication: .committed(.init(request: row.input.reference, commit: .fresh(),
                    output: .init(metadata: original.metadata, content: content))))
            return .init(items: [bad] + page.items.dropFirst(), next: page.next)
        default: return page
        }
    }
    func publishClipboardRetention(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot> {
        lock.withLock { calls += 1 }
        if currentMode == .failPublish { throw TaskPersistenceError.unavailable }
        let result = try store.publishClipboardRetention(reference)
        guard case .committed(let receipt) = result else { return result }
        switch currentMode {
        case .wrongReceiptRef:
            return .committed(.init(request: .init(library: reference.library, invocation: .fresh(), request: .fresh()),
                commit: receipt.commit, output: receipt.output))
        case .wrongReceiptContent:
            let old = receipt.output.content
            let content = try ResourceContentVersion(reference: old.reference, filename: old.filename, mediaType: old.mediaType,
                byteCount: old.byteCount, digest: String(repeating: "0", count: 64))
            return try .committed(.init(request: receipt.request, commit: receipt.commit,
                output: .init(metadata: receipt.output.metadata, content: content)))
        default: return result
        }
    }
    func resolveClipboardRetention(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? {
        try store.resolveClipboardRetention(reference)
    }
    private func altered(_ value: ClipboardRetentionSnapshot, wrongReference: Bool) throws -> ClipboardRetentionSnapshot {
        let input = value.input, old = input.metadata
        let reference = wrongReference ? CommitRequestRef(library: input.reference.library, invocation: .fresh(), request: .fresh()) : input.reference
        let metadata = try ResourceMetadata(reference: old.reference, name: wrongReference ? old.name : "Foreign header",
            notes: old.notes, createdAt: old.createdAt, modifiedAt: old.modifiedAt)
        let changed = try ClipboardRetentionInput(reference: reference, observation: input.observation, metadata: metadata,
            version: input.version, filename: input.filename, mediaType: input.mediaType)
        guard case .create(let snapshot) = value.request.mutation else { throw CoreClipboardFailure.invalidTarget }
        return try .init(input: changed, request: .init(reference: reference, mutation: .create(.init(metadata: metadata, content: snapshot.content))))
    }
}
