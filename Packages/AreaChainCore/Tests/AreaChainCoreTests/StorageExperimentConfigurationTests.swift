#if os(macOS)
import ApplicationCore
import CoreContracts
import Darwin
import Foundation
import GRDB
@testable import LocalData
@testable import TaskStoreProcessProbe
import XCTest

final class StorageExperimentConfigurationTests: XCTestCase {
    private func input(engine: String = "grdb", journal: String = "wal") throws -> StorageExperimentInput {
        let object: [String: Any] = ["engine": engine, "journal": journal, "build": StorageExperimentInput.Build.actual.rawValue,
                                     "scale": 10, "samples": 5, "seed": 7_341]
        return try JSONDecoder().decode(StorageExperimentInput.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testOnlyTopLevelBindingProvidesOneValidatedBusyRequest() throws {
        let unbound = try input()
        XCTAssertNil(unbound.connectionBusyMilliseconds)
        let fixture = try TaskStoreExamples()
        XCTAssertThrowsError(try StorageExperiment.open(unbound, root: fixture.root, library: ContractExamples.library)) {
            XCTAssertEqual($0 as? StorageExperimentIssue, .invalidBusyMilliseconds)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.url.path))
        for value in [0, 200, 3_000] { XCTAssertEqual(try unbound.bindingBusyMilliseconds(value).connectionBusyMilliseconds, value) }
        for value in [-1, 3_001, Int.max] {
            XCTAssertThrowsError(try unbound.bindingBusyMilliseconds(value)) {
                XCTAssertEqual($0 as? StorageExperimentIssue, .invalidBusyMilliseconds)
            }
        }
        let bound = try unbound.bindingBusyMilliseconds(3_000)
        XCTAssertThrowsError(try bound.bindingBusyMilliseconds(200)) { XCTAssertEqual($0 as? StorageExperimentIssue, .invalidBusyMilliseconds) }
        XCTAssertEqual(try bound.bindingBusyMilliseconds(3_000).connectionBusyMilliseconds, 3_000)
    }

    func testActualBusyJournalFKAndSynchronousMismatchAreRejected() throws {
        let fixture = try TaskStoreExamples()
        let store = try TemporaryTaskStore(temporaryRoot: fixture.root, scope: DomainExamples.scope)
        defer { try? store.close() }
        let actual = try store.readConnectionSettings()
        let requested = try input().bindingBusyMilliseconds(3_000)
        XCTAssertEqual(actual.busyMilliseconds, 200)
        XCTAssertThrowsError(try StorageExperiment.validateWriterSettings(actual, input: requested)) {
            XCTAssertEqual($0 as? StorageExperimentIssue, .writerSettingsMismatch)
        }
        let matching = try input().bindingBusyMilliseconds(200)
        try StorageExperiment.validateWriterSettings(actual, input: matching)
        XCTAssertThrowsError(try StorageExperiment.validateWriterSettings(actual, input: input(journal: "delete").bindingBusyMilliseconds(200)))
        for pragma in ["foreign_keys=OFF", "synchronous=NORMAL"] {
            try store.queue.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA foreign_keys=ON; PRAGMA synchronous=FULL")
                try db.execute(sql: "PRAGMA \(pragma)")
            }
            XCTAssertThrowsError(try StorageExperiment.validateWriterSettings(store.readConnectionSettings(), input: matching)) {
                XCTAssertEqual($0 as? StorageExperimentIssue, .writerSettingsMismatch)
            }
        }
    }

    func testBothRealConstructorsBindRequestAndSnapshotsDoNotExposeConnection() throws {
        for journal in ["wal", "delete"] {
            let fixture = try TaskStoreExamples()
            let bound = try input(journal: journal).bindingBusyMilliseconds(3_000)
            let first = try StorageExperiment.open(bound, root: fixture.root, library: ContractExamples.library)
            defer { try? first.close() }
            let second = try StorageExperiment.open(bound, root: fixture.root, library: ContractExamples.library)
            defer { try? second.close() }
            for lease in [first, second] {
                let actual = try XCTUnwrap(StorageExperiment.checkedWriterSettings(lease, input: bound))
                XCTAssertEqual(actual.busyMilliseconds, 3_000)
                XCTAssertEqual(actual.journal, journal)
                XCTAssertEqual(actual.synchronous, 2)
                XCTAssertTrue(actual.foreignKeys)
                XCTAssertFalse(try XCTUnwrap(lease.grdbStore).auditSnapshot.connectionExposed)
                XCTAssertFalse(try XCTUnwrap(lease.grdbStore).auditSnapshot.hasCommittedRecord)
            }
        }
    }

    func testCoreDataWriterSettingsRemainNotApplicableAndUnknown() throws {
        let fixture = try TaskStoreExamples()
        let bound = try input(engine: "coreData").bindingBusyMilliseconds(3_000)
        let lease = try StorageExperiment.open(bound, root: fixture.root, library: ContractExamples.library)
        defer { try? lease.close() }
        XCTAssertNil(lease.grdbStore)
        XCTAssertNil(try StorageExperiment.checkedWriterSettings(lease, input: bound))
    }

    func testActualHelperReportsInvalidRequestAsIdentifiedFailureAndExitsWithoutAnonymousTail() throws {
        let fixture = try TaskStoreExamples()
        let original = try DomainExamples.occurrence()
        let base = ProcessProbeInput(root: fixture.root, original: original, mode: "storageExperiment", busyMilliseconds: -1)
        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any])
        wire["experiment"] = ["engine": "grdb", "scale": 10, "samples": 5, "seed": 7_341, "journal": "wal",
                              "build": StorageExperimentInput.Build.actual.rawValue]
        let child = try TaskStoreProcessFixture(requestData: JSONSerialization.data(withJSONObject: wire))
        defer { child.cleanup() }
        let event = try child.event("experimentResult")
        XCTAssertEqual(event.pid, child.process.processIdentifier)
        let result = try XCTUnwrap(event.experiment)
        XCTAssertEqual(result.engine, "grdb")
        XCTAssertEqual(result.requested, 10)
        XCTAssertEqual(result.requestedBusyMilliseconds, -1)
        XCTAssertEqual(result.status, "failed")
        XCTAssertEqual(result.failureCategory, "invalidBusyMilliseconds")
        XCTAssertEqual(result.phase, "start")
        XCTAssertEqual(result.completed, 0)
        XCTAssertTrue(child.waitForExit())
        XCTAssertEqual(child.process.terminationStatus, 2)
        do {
            _ = try child.event("rejected")
            XCTFail("已识别失败之后不能追加匿名拒绝")
        } catch ProcessProbeFailure.exitedEarly(let expected, let observed) {
            XCTAssertEqual(expected, "rejected")
            XCTAssertEqual(observed, [])
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.url.path))
    }

    func testFailureFramePreservesPIDEnginePhaseCountsAndClosedCause() throws {
        var evidence = StorageExperimentEvidence(engine: "grdb", requested: 10_000, requestedJournal: "wal",
            requestedBuild: StorageExperimentInput.Build.actual.rawValue, requestedBusyMilliseconds: 3_000,
            writerSettingsApplicability: "observed")
        evidence.phase = "twoWriterCASIncludingVerification"; evidence.completed = 10_000
        evidence.casSavedCount = 1; evidence.casRejectedCategories = ["busy"]
        let event = StorageExperiment.failureEvent(evidence, error: StorageExperimentIssue.casBusy)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(event)) as? [String: Any])
        XCTAssertEqual(object["pid"] as? Int32, getpid())
        XCTAssertEqual(object["event"] as? String, "experimentResult")
        let result = try XCTUnwrap(object["experiment"] as? [String: Any])
        XCTAssertEqual(result["engine"] as? String, "grdb")
        XCTAssertEqual(result["status"] as? String, "failed")
        XCTAssertEqual(result["failureCategory"] as? String, "casBusy")
        XCTAssertEqual(result["phase"] as? String, "twoWriterCASIncludingVerification")
        XCTAssertEqual(result["completed"] as? Int, 10_000)
        XCTAssertEqual(result["casSavedCount"] as? Int, 1)
        XCTAssertEqual(result["casRejectedCategories"] as? [String], ["busy"])
        XCTAssertEqual(evidence.status, "running")
        let privateError = NSError(domain: "private-user-text", code: 42)
        XCTAssertEqual(StorageExperiment.failureEvent(evidence, error: privateError).experiment?.failureCategory, "probeFailure")
    }
}
#endif
