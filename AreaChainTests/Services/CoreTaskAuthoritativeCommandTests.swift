import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import SQLite3
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreTaskAuthoritativeCommandTests {
    @Test func commandsEditCompleteAndReopenRanks101And201WithoutLoadingThem() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let ordered = try seed201(fixture)
        #expect(fixture.session.items.count == 100)
        for index in [100, 200] {
            let item = ordered[index]
            #expect(!fixture.session.items.contains { $0.occurrence.reference == item.occurrence.reference })
            fixture.session.commandDraft = "/task edit \"\(item.definition.title)\" --title \"Off-page \(index + 1)\" --body \"new body\""
            #expect(fixture.session.submitCommand())
            #expect(try fixture.store.readTask(item.occurrence.reference)?.definition.title == "Off-page \(index + 1)")
            fixture.session.commandDraft = "/task complete " + occurrenceWord(item)
            #expect(fixture.session.submitCommand())
            #expect(try fixture.store.readTask(item.occurrence.reference)?.occurrence.state == .completed)
            fixture.session.commandDraft = "/task reopen " + definitionWord(item)
            #expect(fixture.session.submitCommand())
            #expect(try fixture.store.readTask(item.occurrence.reference)?.occurrence.state == .pending)
            #expect(fixture.session.items.count == 100)
            #expect(!fixture.session.items.contains { $0.occurrence.reference == item.occurrence.reference })
        }
    }

    @Test func duplicateNameHiddenOnAnotherPageNeverChoosesTheVisibleMatch() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let ordered = try seed201(fixture)
        let first = ordered[0], last = ordered[200]
        try edit(first, title: "Duplicate", body: "first", in: fixture)
        try edit(last, title: "Duplicate", body: "last", in: fixture)
        try fixture.session.refresh()
        #expect(fixture.session.items.filter { $0.definition.title == "Duplicate" }.count == 1)
        fixture.session.commandDraft = "/task complete Duplicate"
        #expect(!fixture.session.submitCommand())
        #expect(fixture.port.targetReads.last == .name("Duplicate"))
        #expect(try fixture.store.readTask(first.occurrence.reference)?.occurrence.state == .pending)
        #expect(try fixture.store.readTask(last.occurrence.reference)?.occurrence.state == .pending)
        #expect(fixture.session.pendingRequest == nil)
        #expect(fixture.session.commandDraft == "/task complete Duplicate")
    }

    @Test func contextsFreezeScopeAndCardinalityButReadTheSameIdentityFresh() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let a = try fixture.seed("A"), b = try fixture.seed("B")
        fixture.session.beginEditing(a)
        try edit(a, title: "A fresh", body: "fresh", in: fixture)
        let current = try fixture.session.input(for: step("/task complete @current"))
        #expect(current.snapshot?.definition.title == "A fresh")
        #expect(current.target == a.occurrence.reference)
        #expect(fixture.session.activeEditDraft?.baseline == a)
        let definitionCurrent = try fixture.session.input(for: step("/task complete @current"), context:
            .init(definitions: [], current: [.definition(a.definition, occurrences: [a.occurrence])]))
        #expect(definitionCurrent.snapshot?.definition.title == "A fresh")
        let selected = try fixture.session.input(for: step("/task complete @selected"), context:
            .init(definitions: [], selected: [.occurrence(a.occurrence), .occurrence(a.occurrence)]))
        #expect(selected.target == a.occurrence.reference)
        let reads = fixture.port.targetReads.count
        #expect(throws: (any Error).self) {
            try fixture.session.input(for: step("/task complete @selected"), context:
                .init(definitions: [], selected: [.occurrence(a.occurrence), .occurrence(b.occurrence)]))
        }
        let foreign = try CoreTaskRequests.mutation(.create, fields: ["title": "foreign"], item: nil, library: .fresh())
        guard case .create(let snapshot) = foreign else { throw CoreTaskFailure.invalidInput }
        #expect(throws: (any Error).self) {
            try fixture.session.input(for: step("/task complete @selected"), context:
                .init(definitions: [], selected: [.occurrence(snapshot.occurrence)]))
        }
        #expect(fixture.port.targetReads.count == reads)
    }

    @Test func partialDefinitionContextCannotHideAnotherExecution() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let a = try fixture.seed("A")
        let extra = try TaskOccurrence(definition: a.definition, id: .fresh(), revision: .fresh())
        try insertExecution(extra, definition: a.definition, into: fixture)
        #expect(try fixture.store.readTarget(.occurrence(extra.reference)).occurrence == extra)
        let partial = TaskTargetCandidate.definition(a.definition, occurrences: [a.occurrence])
        for candidates in [[partial], [.occurrence(a.occurrence), partial]] {
            #expect(throws: (any Error).self) {
                try fixture.session.input(for: step("/task complete @selected"), context:
                    .init(definitions: [], selected: candidates))
            }
            #expect(fixture.port.targetReads.last == .definition(a.definition.reference.object))
        }
        let explicit = try fixture.session.input(for: step("/task complete @selected"), context:
            .init(definitions: [], selected: [.occurrence(a.occurrence)]))
        #expect(explicit.target == a.occurrence.reference)
    }

    @Test func frozenContextExecutionCannotBeReplacedByANewUniqueExecution() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let mutation = try CoreTaskRequests.mutation(.create, fields: ["title": "A"], item: nil, library: fixture.library)
        guard case .create(let a) = mutation else { throw CoreTaskFailure.invalidInput }
        try fixture.store.createTask(a.definition, occurrence: a.occurrence)
        try fixture.store.createDocument(a.document)
        try removeOccurrence(a, from: fixture)
        let replacement = try TaskOccurrence(definition: a.definition, id: .fresh(), revision: .fresh())
        try insertExecution(replacement, definition: a.definition, into: fixture)
        let canonical = try fixture.store.readTarget(.definition(a.definition.reference.object))
        #expect(canonical.occurrence.reference == replacement.reference)
        let partial = TaskTargetCandidate.definition(a.definition, occurrences: [a.occurrence])
        for candidates in [[partial], [.occurrence(a.occurrence), partial]] {
            #expect(throws: (any Error).self) {
                try fixture.session.input(for: step("/task complete @selected"), context:
                    .init(definitions: [], selected: candidates))
            }
        }
        #expect(try fixture.store.readTask(replacement.reference)?.occurrence.state == .pending)
    }

    @Test func concurrentEditAfterAuthorityReadRejectsWithoutRereadingOrLosingCommand() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let a = try fixture.seed("A")
        fixture.port.afterNextTargetRead { try edit(a, title: "external", body: "external body", in: fixture) }
        let source = "/task edit A --title user --body user-body"
        fixture.session.commandDraft = source
        #expect(!fixture.session.submitCommand())
        #expect(fixture.port.targetReads.count == 1)
        #expect(fixture.session.commandDraft == source)
        #expect(fixture.session.pendingRequest == nil)
        #expect(try fixture.store.readTask(a.occurrence.reference)?.definition.title == "external")
        #expect(fixture.session.messageKey == "core.tasks.conflict")
    }

    @Test func stateCommandDoesNotInventDefinitionOrDocumentCASDependencies() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let a = try fixture.seed("A")
        fixture.port.afterNextTargetRead { try edit(a, title: "external", body: "external body", in: fixture) }
        fixture.session.commandDraft = "/task complete " + occurrenceWord(a)
        #expect(fixture.session.submitCommand())
        #expect(fixture.port.targetReads.count == 1)
        let stored = try fixture.store.readTask(a.occurrence.reference)
        let saved = try #require(stored)
        #expect(saved.definition.title == "external")
        #expect(CoreTaskEditDraft.text(saved) == "external body")
        #expect(saved.occurrence.state == .completed)
    }

    @Test func buttonDraftAndCommandRetryKeepTheirOriginalBaselinesAndRequest() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let a = try fixture.seed("A")
        fixture.session.beginEditing(a)
        let draft = try #require(fixture.session.activeEditDraft)
        draft.title = "draft title"; draft.body = "draft body"
        try edit(a, title: "external", body: "external body", in: fixture)
        #expect(!fixture.session.save(draft))
        #expect(fixture.port.targetReads.isEmpty)
        #expect(draft.baseline == a && draft.title == "draft title" && draft.body == "draft body")
        fixture.session.commandDraft = "/task edit external --title blocked --body blocked"
        #expect(!fixture.session.submitCommand())
        #expect(fixture.session.pendingRequest == nil)
        #expect(try fixture.store.readTask(a.occurrence.reference)?.definition.title == "external")
        #expect(draft.baseline == a && draft.title == "draft title" && draft.body == "draft body")
        // 同对象脏稿按已确认策略拒绝完整编辑；原请求恢复在另一对象上继续验证。
        _ = try fixture.seed("Other")
        fixture.port.behavior = .failBeforeCommit
        fixture.session.commandDraft = "/task edit Other --title command --body command-body"
        #expect(!fixture.session.submitCommand())
        let pending = try #require(fixture.session.pendingRequest)
        let reads = fixture.port.targetReads.count
        #expect(fixture.session.invoke(.retry))
        #expect(fixture.port.targetReads.count == reads)
        #expect(fixture.port.requests.last == pending)
        #expect(fixture.session.activeEditDraft === draft)
        #expect(draft.baseline == a && draft.title == "draft title")
    }

    @Test func openingAnotherCleanExecutionRefreshesItsOwnSnapshotWithoutCopyingTheAcknowledgedOccurrence() throws {
        let fixture = try CoreTaskSessionFixture(); defer { fixture.close() }
        let mutation = try CoreTaskRequests.mutation(.create, fields: ["title": "Shared", "body": "old"], item: nil, library: fixture.library)
        guard case .create(let a) = mutation else { throw CoreTaskFailure.invalidInput }
        try fixture.store.createTask(a.definition, occurrence: a.occurrence)
        try fixture.store.createDocument(a.document)
        let occurrence = try TaskOccurrence(definition: a.definition, id: .fresh(), revision: .fresh())
        try insertExecution(occurrence, definition: a.definition, into: fixture)
        let b = try #require(try fixture.store.readTask(occurrence.reference))
        fixture.session.beginEditing(b)
        let originalB = try #require(fixture.session.activeEditDraft)
        fixture.session.beginEditing(a)
        fixture.session.commandDraft = "/task edit " + occurrenceWord(a) + " --title Shared --body updated"
        #expect(fixture.session.submitCommand())
        #expect(fixture.session.editDrafts[b.occurrence.reference] === originalB)
        #expect(originalB.baseline.occurrence.reference == b.occurrence.reference)
        fixture.session.commandDraft = "/task open " + occurrenceWord(b)
        #expect(fixture.session.submitCommand())
        let currentB = try #require(fixture.session.activeEditDraft)
        let canonical = try #require(try fixture.store.readTask(b.occurrence.reference))
        #expect(currentB.baseline == canonical)
        #expect(currentB.baseline.occurrence.reference == b.occurrence.reference)
        #expect(currentB.baseline.occurrence.reference != a.occurrence.reference)
        #expect(currentB.body == "updated")
    }

    private func seed201(_ fixture: CoreTaskSessionFixture) throws -> [TaskAggregateSnapshot] {
        for index in 0..<201 { _ = try fixture.seed("Task \(index)") }
        let first = try fixture.store.listTasks(limit: 200, after: nil)
        let next = try #require(first.next)
        let second = try fixture.store.listTasks(limit: 200, after: next)
        let result = first.items + second.items
        try #require(result.count == 201)
        return result
    }

    private func edit(_ snapshot: TaskAggregateSnapshot, title: String, body: String,
                      in fixture: CoreTaskSessionFixture) throws {
        let mutation = try CoreTaskRequests.mutation(.edit, fields: ["title": title, "body": body], item: snapshot, library: fixture.library)
        _ = try fixture.store.commit(.init(reference: fixture.request(), mutation: mutation))
    }

    private func step(_ source: String) throws -> BoundCommandStep {
        guard case .command(let syntax) = try CommandParser.parse(source) else { throw CoreTaskFailure.invalidInput }
        let bound = try CommandBinder.bind(syntax, registrations: CoreTaskOperation.allCases.map(\.registration))
        return try #require(bound.steps.first)
    }

    private func occurrenceWord(_ item: TaskAggregateSnapshot) -> String {
        let ref = item.occurrence.reference
        return "occ:\(ref.task.library.rawValue.uuidString)/\(ref.task.object.rawValue.uuidString)/\(ref.occurrence.rawValue.uuidString)"
    }

    private func definitionWord(_ item: TaskAggregateSnapshot) -> String {
        let ref = item.definition.reference.object
        return "id:\(ref.library.rawValue.uuidString)/\(ref.object.rawValue.uuidString)"
    }

    private func removeOccurrence(_ item: TaskAggregateSnapshot, from fixture: CoreTaskSessionFixture) throws {
        var database: OpaquePointer?
        let path = fixture.root.appendingPathComponent("tasks.sqlite").path
        try #require(sqlite3_open_v2(path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(database) }
        let ref = item.occurrence.reference
        let identity = """
        library='\(ref.task.library.rawValue.uuidString)' AND task='\(ref.task.object.rawValue.uuidString)'
        AND occurrence='\(ref.occurrence.rawValue.uuidString)'
        """
        let sql = """
        PRAGMA foreign_keys=ON;
        BEGIN IMMEDIATE;
        DELETE FROM occurrence_revisions WHERE \(identity);
        DELETE FROM occurrences WHERE \(identity);
        COMMIT;
        """
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
        try #require(sqlite3_changes(database) == 1)
    }

    private func insertExecution(_ occurrence: TaskOccurrence, definition: TaskDefinition,
                                 into fixture: CoreTaskSessionFixture) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AreaChain-Execution-Fixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let source = try TemporaryTaskStore(temporaryRoot: root, scope: .init(library: fixture.library))
        defer { try? source.close(); try? FileManager.default.removeItem(at: root) }
        // 合法执行载荷只由真实旧 Port 编码；故障装配不复制私有 codec 或借出产品连接。
        try source.createTask(definition, occurrence: occurrence)
        var database: OpaquePointer?
        try #require(sqlite3_open_v2(fixture.root.appendingPathComponent("tasks.sqlite").path,
                                    &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(database) }
        let path = root.appendingPathComponent("tasks.sqlite").path.replacingOccurrences(of: "'", with: "''")
        try #require(sqlite3_exec(database, "ATTACH DATABASE '\(path)' AS execution_fixture", nil, nil, nil) == SQLITE_OK)
        // 测试注入跨执行场景，须同时复制真实 Port 写出的执行修订登记，满足正常存储准入。
        let sql = """
        PRAGMA foreign_keys=ON;
        BEGIN IMMEDIATE;
        INSERT INTO main.occurrences(library,task,occurrence,revision,payload)
        SELECT library,task,occurrence,revision,payload FROM execution_fixture.occurrences;
        INSERT INTO main.occurrence_revisions(library,task,occurrence,revision)
        SELECT library,task,occurrence,revision FROM execution_fixture.occurrence_revisions;
        COMMIT;
        """
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
        try #require(sqlite3_changes(database) == 1)
    }
}
