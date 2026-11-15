import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
@testable import AreaChain

final class CoreClipboardRichFaultPort: ClipboardRichConversionPort, @unchecked Sendable {
    enum Mode: Sendable, Equatable { case normal, losePrepare, hidePrepare, rejectPrepare, rejectAccept, regressRead, regressPage, wrongOutcome }
    let store: TemporaryTaskStore
    private let lock = NSLock()
    private var mode: Mode = .normal
    init(_ store: TemporaryTaskStore) { self.store = store }
    func set(_ value: Mode) { lock.withLock { mode = value } }
    private var current: Mode { lock.withLock { mode } }
    func prepareClipboardRich(_ proposal: ClipboardRichProposal) throws -> ClipboardRichPreparation {
        if current == .rejectPrepare { return .rejected(.invalidInput) }
        if current == .hidePrepare { return .indeterminate(proposal.reference) }
        let result = try store.prepareClipboardRich(proposal)
        if current == .losePrepare { throw TaskPersistenceError.unavailable }
        return result
    }
    func acceptClipboardRich(_ acceptance: ClipboardRichAcceptance) throws -> ClipboardRichPreparation {
        if current == .rejectAccept { return .rejected(.invalidInput) }
        return try store.acceptClipboardRich(acceptance)
    }
    func readClipboardRich(_ reference: CommitRequestRef) throws -> ClipboardRichSnapshot? {
        let row = try store.readClipboardRich(reference)
        if current == .regressRead, let row { return try .init(proposal: row.proposal) }
        return row
    }
    func listClipboardRich(limit: Int, after: CommitRequestRef?) throws -> ClipboardRichPage {
        let page = try store.listClipboardRich(limit: limit, after: after)
        if current == .regressPage { return try .init(items: page.items.map { try .init(proposal: $0.proposal) }, next: page.next) }
        return page
    }
    func publishClipboardRich(_ reference: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot> {
        try store.publishClipboardRich(reference)
    }
    func resolveClipboardRich(_ reference: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>? {
        if current == .wrongOutcome { return .indeterminate(.init(library: reference.library, invocation: .fresh(), request: .fresh())) }
        return try store.resolveClipboardRich(reference)
    }
}
