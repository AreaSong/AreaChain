import ApplicationCore
import CoreContracts
import Domain
import Foundation

enum CoreImageEditDraftFailure: Error, Equatable { case conflict, rejected, uncertain, invalidInput }

/// 未确认写入始终重放同一版body/revision；共享port是唯一草稿journal。
@MainActor final class CoreImageEditDraftPersistence {
    private var port: any ImageEditDraftPersistencePort
    private var reserved: [ImageEditDraftRef: [ImageEditDraftSnapshot]] = [:]
    private var confirmed: [ImageEditDraftRevision: ImageEditDraftStamp] = [:]
    private var removals: [ImageEditDraftRef: ImageEditDraftRemoval] = [:]
    private var pending: [ImageEditDraftRef: Pending] = [:]
    private struct Pending {
        let snapshot: ImageEditDraftSnapshot
        let expected: ImageEditDraftRevision?
        var marker = false
    }
    init(port: any ImageEditDraftPersistencePort) { self.port = port }
    func replacePort(_ port: any ImageEditDraftPersistencePort) { self.port = port }
    var hasUnresolvedWrites: Bool { !pending.isEmpty || !removals.isEmpty || reserved.values.contains { !$0.isEmpty } }
    func beginMarkerSave(_ draft: CoreImageEditDraft) throws {
        let body = try draft.body()
        if let current = pending[draft.reference] {
            guard current.marker, current.snapshot.body == body, current.expected == draft.persisted?.revision else {
                throw CoreImageEditDraftFailure.conflict
            }
            return
        }
        pending[draft.reference] = try .init(snapshot: draft.snapshot(), expected: draft.persisted?.revision, marker: true)
    }
    func ownsMarker(_ reference: ImageEditDraftRef, expectedRevision: ImageEditDraftRevision?) -> Bool {
        pending[reference].map { $0.marker && $0.expected == expectedRevision } ?? false
    }
    func confirmedMarker(_ snapshot: ImageEditDraftSnapshot?, expectedRevision: ImageEditDraftRevision?) -> Bool {
        guard let snapshot, let write = pending[snapshot.reference] else { return false }
        return write.marker && write.expected == expectedRevision && write.snapshot == snapshot
    }
    func hasPending(_ reference: ImageEditDraftRef) -> Bool { pending[reference] != nil || removals[reference] != nil }
    func reserveSubmission(_ draft: CoreImageEditDraft) throws -> ImageEditDraftStamp {
        if draft.isDurable, let persisted = draft.persisted {
            confirmed[persisted.revision] = persisted.stamp; return persisted.stamp
        }
        let body = try draft.body()
        if let write = pending[draft.reference], write.snapshot.body == body { return write.snapshot.stamp }
        if let value = reserved[draft.reference]?.last, value.body == body { return value.stamp }
        let value = try draft.snapshot()
        reserved[draft.reference, default: []].append(value)
        return value.stamp
    }
    func hasReserved(_ reference: ImageEditDraftRef) -> Bool { reserved[reference]?.isEmpty == false }
    func isConfirmed(_ stamp: ImageEditDraftStamp) -> Bool { confirmed[stamp.revision] == stamp }
    func beginSave(_ draft: CoreImageEditDraft) throws {
        guard removals[draft.reference] == nil else { throw CoreImageEditDraftFailure.uncertain }
        if draft.isDurable, pending[draft.reference] == nil, !hasReserved(draft.reference) { return }
        if pending[draft.reference] == nil {
            let snapshot: ImageEditDraftSnapshot
            if var queue = reserved[draft.reference], !queue.isEmpty {
                snapshot = queue.removeFirst(); reserved[draft.reference] = queue
            } else { snapshot = try draft.snapshot() }
            pending[draft.reference] = .init(snapshot: snapshot, expected: draft.persisted?.revision)
        }
    }
    func confirmMarker(_ snapshot: ImageEditDraftSnapshot) -> Bool {
        guard let write = pending[snapshot.reference], write.marker, write.snapshot == snapshot else { return false }
        confirmed[snapshot.revision] = snapshot.stamp; pending.removeValue(forKey: snapshot.reference); return true
    }
    func save(_ draft: CoreImageEditDraft, markerReadOnly: Bool = false) async throws {
        guard let write = pending[draft.reference] else {
            guard draft.isDurable else { throw CoreImageEditDraftFailure.invalidInput }; return
        }
        if write.marker, try draft.body() != write.snapshot.body { throw CoreImageEditDraftFailure.conflict }
        let port = self.port
        if write.marker {
            let recorded = try await Self.io { try port.readImageEditDraft(write.snapshot.reference) }
            if recorded == write.snapshot {
                try draft.acceptPersistence(write.snapshot, expectedRevision: write.expected)
                _ = confirmMarker(write.snapshot); return
            }
            if markerReadOnly { throw CoreImageEditDraftFailure.conflict }
        }
        let outcome: ImageEditDraftWriteOutcome
        do { outcome = try await Self.io { try port.saveImageEditDraft(write.snapshot, expectedRevision: write.expected) } }
        catch { throw CoreImageEditDraftFailure.uncertain }
        switch outcome {
        case .saved(let value):
            guard value == write.snapshot else { throw CoreImageEditDraftFailure.invalidInput }
            try draft.acceptPersistence(value, expectedRevision: write.expected)
            confirmed[value.revision] = value.stamp
            pending.removeValue(forKey: draft.reference)
        case .unchanged(let value):
            guard value.reference == write.snapshot.reference, value.body == write.snapshot.body else {
                throw CoreImageEditDraftFailure.invalidInput
            }
            try draft.acceptPersistence(value, expectedRevision: write.expected)
            confirmed[value.revision] = value.stamp
            pending.removeValue(forKey: draft.reference)
        case .conflict:
            pending.removeValue(forKey: draft.reference); throw CoreImageEditDraftFailure.conflict
        case .rejected:
            pending.removeValue(forKey: draft.reference); throw CoreImageEditDraftFailure.rejected
        case .indeterminate(let stamp):
            guard stamp == write.snapshot.stamp else { throw CoreImageEditDraftFailure.invalidInput }
            throw CoreImageEditDraftFailure.uncertain
        }
    }
    func remove(_ draft: CoreImageEditDraft) async throws {
        guard pending[draft.reference] == nil else { throw CoreImageEditDraftFailure.uncertain }
        guard let persisted = draft.persisted else { return }
        if removals[draft.reference] == nil {
            removals[draft.reference] = try .init(reference: draft.reference, expectedRevision: persisted.revision, revision: .fresh())
        }
        guard let request = removals[draft.reference] else { throw CoreImageEditDraftFailure.invalidInput }
        let port = self.port
        let result = try await Self.io { try port.removeImageEditDraft(request) }
        switch result {
        case .removed(let revision):
            guard revision == request.revision else { throw CoreImageEditDraftFailure.invalidInput }
            removals.removeValue(forKey: draft.reference)
        case .conflict:
            removals.removeValue(forKey: draft.reference); throw CoreImageEditDraftFailure.conflict
        case .rejected:
            removals.removeValue(forKey: draft.reference); throw CoreImageEditDraftFailure.rejected
        case .indeterminate: throw CoreImageEditDraftFailure.uncertain
        }
    }
    func page(after: ImageEditDraftID? = nil) async throws -> ImageEditDraftPage {
        let port = self.port
        return try await Self.io { try port.listImageEditDrafts(limit: 200, after: after) }
    }
    func read(_ reference: ImageEditDraftRef) async throws -> ImageEditDraftSnapshot? {
        let port = self.port
        return try await Self.io { try port.readImageEditDraft(reference) }
    }
    nonisolated private static func io<T: Sendable>(_ action: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated, operation: action).value
    }
}
