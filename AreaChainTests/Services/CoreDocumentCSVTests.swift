import AppKit
import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreDocumentCSVTests {
    @Test(arguments: ["task", "record"])
    func fixedSourceImportAndOrdinalExportUseTheSameSavedTable(owner: String) async throws {
        let f = try CSVWorkspaceFixture(); defer { f.close() }
        let original = try f.source("\"\u{FEFF} e\u{301} \",\"a\r\nb\",\r\n=literal,\"\"\"quoted\"\"\",尾格\r\n")
        let updated = try f.source("later current", replacing: original)
        try f.create(owner)
        try #require(f.command("/content table-add Owner --owner \(owner)"))
        let previous = try f.saved(owner)
        let oldTable = try #require(CoreDocumentOperations.tableBlocks(in: previous).first)
        let path = owner == "task" ? "/content table-import" : "/正文 导入表格"
        let command = "\(path) Owner --owner \(owner) --resource CSV --version \(original.content.reference.contentRevision.rawValue) --before-table-index 1"
        #expect(!f.command(command))
        await f.workspace.tableImport.work?.value
        let saved = try f.saved(owner), tables = CoreDocumentOperations.tableBlocks(in: saved)
        try #require(tables.count == 2)
        #expect(tables[1] == oldTable && f.tasks.commandDraft.isEmpty)
        #expect(f.resourcePort.boundedVersionReads == [original.content.reference])
        let source = try f.store.openResource(.fixed(original.content.reference))
        let raw = try #require(source.bytes)
        let expected = try DocumentTableCSV.decode(raw)
        let table = try CoreDocumentOperations.table(tables[0].id, in: saved)
        #expect(f.textBytes(table.rows.map { $0.cells.map(\.text) }) == f.textBytes(expected))
        #expect(!f.command("/content table-export Owner --owner \(owner) --table-index 1 --name exact.csv"))
        await f.delivery.work?.value
        let item = try #require(f.delivery.items.last)
        #expect(item.status == .delivered && item.source == nil)
        #expect(item.tableSource == .init(owner: saved.owner, version: saved.version, block: tables[0].id))
        let exported = try f.exportRows("exact.csv")
        let persisted = try f.saved(owner)
        let storedResource = try f.store.readResource(original.metadata.reference.object)
        #expect(f.textBytes(exported) == f.textBytes(expected))
        #expect(persisted == saved && f.tasks.commandDraft.isEmpty)
        #expect(storedResource == updated)
    }

    @Test(arguments: ["task", "record"])
    func unknownImportRetriesTheOriginalEditsAfterTheCSVChanges(owner: String) async throws {
        let f = try CSVWorkspaceFixture(); defer { f.close() }
        let old = try f.source("old,\"exact cells\"")
        try f.create(owner)
        if owner == "task" { f.taskPort.behavior = .loseReply } else { f.recordPort.loseNextReply() }
        #expect(!f.command("/content table-import Owner --owner \(owner) --resource CSV"))
        await f.workspace.tableImport.work?.value
        let first = try f.saved(owner)
        let block = try #require(CoreDocumentOperations.tableBlocks(in: first).first)
        #expect(f.taskPort.requests.count + f.recordPort.requests.count == 2)
        #expect(f.tasks.pendingRequest != nil || !f.records.pendingReferences.isEmpty)
        _ = try f.source("new,current", replacing: old)
        let object = first.owner.object
        let retry = owner == "task" ? "/task retry" : "/record retry id:\(object.library.rawValue)/\(object.object.rawValue)"
        try #require(f.command(retry))
        let stored = try f.saved(owner)
        #expect(stored == first && CoreDocumentOperations.tableBlocks(in: stored) == [block])
        #expect(f.resourcePort.boundedVersionReads == [old.content.reference])
        if owner == "task" {
            #expect(f.taskPort.requests[1] == f.taskPort.requests[2])
        } else { #expect(f.recordPort.requests[1] == f.recordPort.requests[2]) }
    }

    @Test(arguments: ["laterText", "sameText", "undo", "leave", "replace", "resourcePort", "recordPort"])
    func delayedImportCannotOverwriteLaterInputDraftOrWorkspaceContext(change: String) async throws {
        let f = try CSVWorkspaceFixture(); defer { f.close() }
        let csv = try f.source("blocked,late")
        try f.create("record")
        try #require(f.command("/record open Owner"))
        let editor = try #require(f.records.activeDraft?.document)
        let initial = editor.document
        let hold = f.resourcePort.holdVersion(csv.content.reference)
        let command = "/content table-import @current --owner record --resource CSV --draft"
        #expect(!f.command(command))
        try await hold.wait()
        switch change {
        case "laterText": f.tasks.commandDraft = "later text"
        case "sameText": f.tasks.commandDraft = command
        case "undo":
            try CoreDocumentOperations.apply(.insertTable(before: nil), to: editor)
            try editor.undoDraft()
            #expect(editor.document == initial)
        case "leave":
            f.workspace.navigation.selectedTab = .allItems
            f.workspace.navigation.selectedTab = .diary
        case "resourcePort": f.workspace.resources?.replacePort(f.store)
        case "recordPort": f.records.replacePort(f.store)
        default: f.workspace.replaceObjectPort(f.store)
        }
        hold.release(); await f.workspace.tableImport.work?.value
        #expect(editor.document == initial && f.records.activeDraft?.document === editor)
        #expect(f.tasks.commandDraft == (change == "laterText" ? "later text" : command))
        let persisted = try f.saved("record")
        #expect(persisted == initial && f.recordPort.requests.count == 1)
    }

    @Test func exportConflictKeepsExternalBytesAndCannotBeRecoveredFromResourceUI() async throws {
        let f = try CSVWorkspaceFixture { base in
            .init(changeCount: base.changeCount, write: { id, target, payload in
                _ = try await base.write(id, target, payload)
                throw CoreResourceDeliveryFailure.uncertain
            }, resolve: base.resolve)
        }
        defer { f.close() }
        let resource = try f.source("saved,table")
        try f.create("record")
        #expect(!f.command("/content table-import Owner --owner record --resource CSV"))
        await f.workspace.tableImport.work?.value
        #expect(!f.command("/content table-export Owner --owner record --table-index 1 --name protected.csv"))
        await f.delivery.work?.value
        let item = try #require(f.delivery.items.last), owner = try #require(item.tableSource?.owner)
        #expect(item.status == .uncertain && !f.delivery.canClose)
        let external = Data("external replacement".utf8), url = f.files.root.appendingPathComponent("protected.csv")
        try external.write(to: url, options: .atomic)
        #expect(!f.workspace.invokeResourceDelivery(.retry, input: .init(source: resource.content.reference, request: item.id)))
        #expect(f.delivery.work == nil && f.delivery.items.last?.status == .uncertain)
        #expect(!f.command("/delivery retry \(item.id)")); await f.delivery.work?.value
        #expect(f.delivery.items.last?.status == .conflicted)
        #expect(f.workspace.invokeResourceDelivery(.abandon, input: .init(request: item.id, tableOwner: owner)))
        #expect(f.delivery.canClose && f.delivery.items.last?.status == .abandoned)
        let retained = try Data(contentsOf: url)
        #expect(retained == external)
    }

    @Test func retainedTableCancelCannotCancelTheNewRequestForTheSameName() async throws {
        let hold = CoreSearchBarrier()
        var writes = 0
        let f = try CSVWorkspaceFixture { base in
            .init(changeCount: base.changeCount, write: { id, target, payload in
                writes += 1
                if writes == 2 { await Task.detached { hold.pause() }.value }
                try Task.checkCancellation()
                return try await base.write(id, target, payload)
            }, resolve: base.resolve)
        }
        defer { hold.release(); f.close() }
        _ = try f.source("old,text")
        try f.create("task")
        #expect(!f.command("/content table-import Owner --owner task --resource CSV"))
        await f.workspace.tableImport.work?.value
        let command = "/content table-export Owner --owner task --table-index 1 --name same.csv"
        #expect(!f.command(command)); await f.delivery.work?.value
        let first = try #require(f.delivery.items.last), owner = try #require(first.tableSource?.owner)
        #expect(first.status == .delivered)
        #expect(!f.command(command)); try await hold.wait()
        let second = try #require(f.delivery.activeRequest)
        #expect(second != first.id)
        #expect(!f.workspace.invokeResourceDelivery(.cancel, input: .init(request: first.id, tableOwner: owner)))
        f.tasks.commandDraft = command
        hold.release(); await f.delivery.work?.value
        #expect(f.delivery.items.last?.status == .conflicted && f.tasks.commandDraft == command)
        let retained = try f.exportRows("same.csv")
        #expect(retained == [["old", "text"]])
    }

    @Test func draftOrStaleObservedTableCannotBeExportedAndMalformedImportCannotWrite() async throws {
        let f = try CSVWorkspaceFixture(); defer { f.close() }
        let bad = try f.source("a,b\nwrong")
        try f.create("record")
        let initial = try f.saved("record")
        #expect(!f.command("/content table-import Owner --owner record --resource CSV")); await f.workspace.tableImport.work?.value
        let unchanged = try f.saved("record")
        #expect(unchanged == initial && f.tasks.messageKey == "content.table.csv.invalid")
        _ = try f.source("good,table", replacing: bad)
        #expect(!f.command("/content table-import Owner --owner record --resource CSV")); await f.workspace.tableImport.work?.value
        try #require(f.command("/record open Owner"))
        let editor = try #require(f.records.activeDraft?.document), baseline = editor.baseline
        let saved = try #require(CoreDocumentOperations.tableBlocks(in: baseline).first)
        let table = try CoreDocumentOperations.table(saved.id, in: baseline)
        let cell = try #require(table.rows.first?.id), column = try #require(table.columns.first)
        try CoreDocumentOperations.apply(.setCell(saved.id, row: cell, column: column, text: "unsaved"), to: editor)
        let seen = try #require(CoreDocumentOperations.tableBlocks(in: editor.document).first)
        f.workspace.exportSavedTable(baseline, seen: seen)
        #expect(f.delivery.items.isEmpty && f.tasks.messageKey == "content.table.csv.saveOrRefresh")
        let reads = f.resourcePort.boundedVersionReads
        #expect(!f.command("/content table-import Owner --owner record --resource CSV"))
        #expect(f.resourcePort.boundedVersionReads == reads && f.workspace.tableImport.work == nil)
        try #require(f.command("/record draft-save @current"))
        f.workspace.exportSavedTable(baseline, seen: saved)
        #expect(f.delivery.items.isEmpty && f.tasks.messageKey == "content.table.csv.saveOrRefresh")
    }

    @Test func recoveringUncertainExportUsesOriginalBytesAfterTheSavedTableChanges() async throws {
        var attempts: [UUID] = []
        let f = try CSVWorkspaceFixture { base in
            .init(changeCount: base.changeCount, write: { id, target, payload in
                attempts.append(id)
                if attempts.count == 1 { throw CoreResourceDeliveryFailure.uncertain }
                return try await base.write(id, target, payload)
            }, resolve: base.resolve)
        }
        defer { f.close() }
        _ = try f.source("before,unchanged")
        try f.create("record")
        #expect(!f.command("/content table-import Owner --owner record --resource CSV")); await f.workspace.tableImport.work?.value
        let command = "/content table-export Owner --owner record --table-index 1 --name frozen.csv"
        #expect(!f.command(command)); await f.delivery.work?.value
        let original = try #require(f.delivery.items.last), owner = try #require(original.tableSource?.owner)
        #expect(original.status == .uncertain)
        try #require(f.command("/content cell-set Owner --owner record --table-index 1 --row-index 1 --column-index 1 --text after"))
        f.tasks.commandDraft = command
        #expect(!f.workspace.invokeResourceDelivery(.retry, input: .init(request: original.id, tableOwner: owner)))
        await f.delivery.work?.value
        let file = try f.exportRows("frozen.csv")
        #expect(file == [["before", "unchanged"]] && attempts == [original.id, original.id])
        #expect(f.delivery.items.last?.tableSource == original.tableSource && f.tasks.commandDraft == command)
        #expect(f.delivery.items.last?.status == .delivered)
    }
}

@MainActor final class CSVWorkspaceFixture {
    let disk: OrdinaryLibraryWorkspaceFixture
    let store: TemporaryTaskStore
    let taskPort: CoreTaskFaultPort
    let recordPort: CoreRecordAcknowledgementPort
    let resourcePort: CoreResourceWorkspacePort
    let files: CoreResourceDeliveryFiles
    let delivery: CoreResourceDeliverySession
    let workspace: CoreWorkspaceSession
    var tasks: CoreTaskSession { workspace.tasks }
    var records: CoreRecordSession { workspace.records }

    init(existing: OrdinaryLibraryWorkspaceFixture? = nil, effects: ((CoreResourceDeliveryEffects) -> CoreResourceDeliveryEffects)? = nil) throws {
        disk = try existing ?? OrdinaryLibraryWorkspaceFixture()
        let opened = try existing == nil ? disk.slot.createAndOpen() : disk.slot.openExisting()
        store = opened.store; taskPort = CoreTaskFaultPort(store); recordPort = CoreRecordAcknowledgementPort(store)
        resourcePort = CoreResourceWorkspacePort(store)
        let descriptor = try InteractiveQASessionDescriptor.create(identifier: try #require(Bundle.main.bundleIdentifier), sessionID: UUID(),
            temporary: disk.libraryRoot.deletingLastPathComponent())
        let files = try CoreResourceDeliveryFiles.testing(session: descriptor); self.files = files
        let base = CoreResourceDeliveryEffects(changeCount: { 0 }, write: { id, target, payload in
            guard case .file(let name) = target else { throw CoreResourceDeliveryFailure.unavailable }
            return try files.write(id, name: name, payload: payload)
        }, resolve: { id, target, payload in
            guard case .file(let name) = target else { throw CoreResourceDeliveryFailure.unavailable }
            return try files.resolve(id, name: name, payload: payload)
        })
        let tasks = CoreTaskSession(port: taskPort, library: opened.library)
        let records = try CoreRecordSession(port: recordPort, library: opened.library, commandBuffer: tasks.commandBuffer)
        let resources = CoreResourceSession(port: resourcePort, library: opened.library, commandBuffer: tasks.commandBuffer)
        delivery = .init(resources: resourcePort, library: opened.library, commandBuffer: tasks.commandBuffer, effects: effects?(base) ?? base)
        workspace = .init(tasks: tasks, records: records, objects: store, navigation: WorkspaceNavigation(boardSelection: BoardSelection()),
            resources: resources, resourceDelivery: delivery)
    }

    func close() { workspace.tableImport.cancel(); resourcePort.releaseAll(); delivery.cancel(); try? store.close() }
    func command(_ text: String) -> Bool { tasks.commandDraft = text; return tasks.submitCommand() }
    func create(_ owner: String) throws { try #require(command("/\(owner) create --title Owner")) }
    func saved(_ owner: String) throws -> ContentDocument {
        try owner == "task" ? store.readTarget(.name("Owner")).document : store.readRecordTarget(.name("Owner")).document
    }
    func textBytes(_ rows: [[String]]) -> [[[UInt8]]] { rows.map { $0.map { Array($0.utf8) } } }
    func exportRows(_ filename: String) throws -> [[String]] { try DocumentTableCSV.decode(Data(contentsOf: files.root.appendingPathComponent(filename))) }

    func source(_ csv: String, replacing previous: ResourceSnapshot? = nil, name: String = "CSV") throws -> ResourceSnapshot {
        let library = workspace.library, now = try Instant(.now)
        let object = previous?.metadata.reference.object ?? .init(library: library, object: .fresh())
        let ref = CommitRequestRef(library: library, invocation: .fresh(), request: .fresh())
        let content = try store.stageResource(.init(request: ref, version: .init(object: object, contentRevision: .fresh()),
            filename: name + ".csv", mediaType: "text/csv", data: Data(csv.utf8)))
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: name,
            createdAt: previous?.metadata.createdAt ?? now, modifiedAt: now)
        let mutation: LocalResourceMutation
        if let previous { mutation = .edit(.init(metadata: metadata, expectedRevision: previous.metadata.reference.revision, content: content)) }
        else { mutation = .create(try .init(metadata: metadata, content: content)) }
        let receipt = try store.commitResource(.init(reference: ref, mutation: mutation))
        guard case .committed(let result) = receipt else { throw CoreResourceFailure.invalidInput }
        return result.output
    }
}
