import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@MainActor final class CoreClipboardTextFixture {
    let base: CoreResourceWorkspaceFixture
    let board: NSPasteboard
    let reader: CoreClipboardObservationReader
    let port: CoreClipboardRecordFaultPort
    let records: CoreClipboardRecords
    let clipboard: CoreClipboardSession
    let workspace: CoreWorkspaceSession
    init() throws {
        base = try CoreResourceWorkspaceFixture()
        let name = "com.areachain.privacy-qa.clipboard.text." + UUID().uuidString
        board = NSPasteboard(name: .init(name)); reader = try .init(name: name)
        port = CoreClipboardRecordFaultPort(base.task.store)
        records = .init(port: port, library: base.task.library, commandBuffer: base.task.session.commandBuffer)
        clipboard = .init(port: base.task.store, library: base.task.library, commandBuffer: base.task.session.commandBuffer,
            reader: reader, records: records)
        workspace = CoreWorkspaceSession(tasks: base.task.session, records: base.records, objects: base.task.store,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()), searchPort: base.searchPort,
            resources: base.resources, clipboard: clipboard)
        workspace.navigation.selectedTab = .clipboard
    }
    @discardableResult func observe(_ text: String) throws -> CoreClipboardSnapshot {
        let item = NSPasteboardItem(); item.setData(Data(text.utf8), forType: .string)
        board.clearContents(); try #require(board.writeObjects([item]))
        try clipboard.observeText(sample: false)
        return try #require(clipboard.observations.first)
    }
    func close() { board.releaseGlobally(); workspace.cancelSearchBeforeStoreClose(); base.close() }
    static func text(_ value: RecordAggregateSnapshot) throws -> String {
        let block = try #require(value.document.blocks.first)
        guard case .paragraph(let text) = block.content else { throw CoreClipboardFailure.invalidTarget }; return text
    }
}

final class CoreClipboardRecordFaultPort: ClipboardRecordPort, @unchecked Sendable {
    enum Mode: Sendable, Equatable {
        case normal, failPublish, losePrepare, losePublish, prepareForeignRef, prepareForeignInput, prepareUnknownWrongRef
        case readForeignInput, readWrongPublication, publishForeignRef, publishWrongOutput
        case resolveForeignRef, resolveUnknownWrongRef, duplicatePage, oversizedPage, foreignCursor, pageWrongPublication
    }
    private let store: any ClipboardRecordPort
    private let lock = NSLock()
    private var mode: Mode = .normal
    private var count = 0
    var publishCalls: Int { lock.withLock { count } }
    private var current: Mode { lock.withLock { mode } }
    init(_ store: any ClipboardRecordPort) { self.store = store }
    func set(_ value: Mode) { lock.withLock { mode = value } }
    func prepareClipboardRecord(_ input: ClipboardRecordInput) throws -> ClipboardRecordPreparation {
        let result = try store.prepareClipboardRecord(input)
        guard case .prepared(let row) = result else { return result }
        switch current {
        case .losePrepare: throw TaskPersistenceError.unavailable
        case .prepareForeignRef: return try .prepared(alter(row, foreignRef: true))
        case .prepareForeignInput: return try .prepared(alter(row, foreignRef: false))
        case .prepareUnknownWrongRef: return .indeterminate(foreignRef(input.reference))
        default: return result
        }
    }
    func readClipboardRecord(_ reference: CommitRequestRef) throws -> ClipboardRecordSnapshot? {
        guard let row = try store.readClipboardRecord(reference) else { return nil }
        switch current {
        case .readForeignInput: return try alter(row, foreignRef: false)
        case .readWrongPublication: return try .init(input: row.input, publication: badOutcome(row, foreignRef: false))
        default: return row
        }
    }
    func listClipboardRecords(limit: Int, after: CommitRequestRef?) throws -> ClipboardRecordPage {
        let page = try store.listClipboardRecords(limit: limit, after: after)
        guard let row = page.items.first else { return page }
        switch current {
        case .duplicatePage: return .init(items: page.items + page.items, next: nil)
        case .oversizedPage: return try .init(items: (0...50).map { _ in try alter(row, foreignRef: true) }, next: nil)
        case .foreignCursor: return .init(items: page.items, next: .init(library: .fresh(), invocation: .fresh(), request: .fresh()))
        case .pageWrongPublication: return try .init(items: [.init(input: row.input, publication: badOutcome(row, foreignRef: false))], next: nil)
        default: return page
        }
    }
    func publishClipboardRecord(_ reference: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot> {
        lock.withLock { count += 1 }
        if current == .failPublish { throw TaskPersistenceError.unavailable }
        let result = try store.publishClipboardRecord(reference)
        if current == .losePublish { return .indeterminate(reference) }
        guard let row = try store.readClipboardRecord(reference) else { return result }
        switch current {
        case .publishForeignRef: return try badOutcome(row, foreignRef: true)
        case .publishWrongOutput: return try badOutcome(row, foreignRef: false)
        default: return result
        }
    }
    func resolveClipboardRecord(_ reference: CommitRequestRef) throws -> CommitOutcome<RecordAggregateSnapshot>? {
        if current == .resolveUnknownWrongRef { return .indeterminate(foreignRef(reference)) }
        if current == .resolveForeignRef, let row = try store.readClipboardRecord(reference) {
            return try badOutcome(row, foreignRef: true)
        }
        return try store.resolveClipboardRecord(reference)
    }
    private func foreignRef(_ ref: CommitRequestRef) -> CommitRequestRef {
        .init(library: ref.library, invocation: .fresh(), request: .fresh())
    }
    private func alter(_ row: ClipboardRecordSnapshot, foreignRef: Bool) throws -> ClipboardRecordSnapshot {
        let old = row.input.record, metadata = old.metadata
        let changed = RecordMetadata(reference: metadata.reference, title: foreignRef ? metadata.title : "Foreign title",
            day: metadata.day, createdAt: metadata.createdAt, modifiedAt: metadata.modifiedAt, protection: metadata.protection)
        let value = try RecordAggregateSnapshot(metadata: changed, document: old.document)
        let ref = foreignRef ? self.foreignRef(row.input.reference) : row.input.reference
        let input = try ClipboardRecordInput(observation: row.input.observation, sourceBytes: row.input.sourceBytes,
            request: .init(reference: ref, mutation: .create(value)))
        return .init(input: input)
    }
    private func badOutcome(_ row: ClipboardRecordSnapshot, foreignRef: Bool) throws -> CommitOutcome<RecordAggregateSnapshot> {
        let old = row.input.record, block = try ContentBlock(id: old.document.blocks[0].id, content: .paragraph("Wrong output"))
        let changed = try RecordAggregateSnapshot(metadata: old.metadata,
            document: .init(owner: old.document.owner, revision: old.document.revision, blocks: [block]))
        return .committed(.init(request: foreignRef ? self.foreignRef(row.input.reference) : row.input.reference,
            commit: .fresh(), output: foreignRef ? old : changed))
    }
}
