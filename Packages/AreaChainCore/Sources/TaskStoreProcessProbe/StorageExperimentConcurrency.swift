#if os(macOS)
import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation
import LocalData

private final class ExperimentWrites: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var saved: [ContentDocument] = []
    private(set) var rejected: [TaskPersistenceError] = []
    private var rejectedCategories: [String] = []
    func success(_ value: ContentDocument) { lock.lock(); defer { lock.unlock() }; saved.append(value) }
    func failure(_ error: Error) {
        lock.lock(); defer { lock.unlock() }
        rejected.append(error as? TaskPersistenceError ?? .unavailable)
        rejectedCategories.append((error as? TaskPersistenceError).map { String(describing: $0) } ?? "nonTaskPersistenceError")
    }

    func diagnose(first: TemporaryConnectionSettings?, second: TemporaryConnectionSettings?) throws {
        lock.lock(); defer { lock.unlock() }
        // 只报告封闭错误枚举与数量，不记录原始 NSError、正文、身份或路径。
        let object: [String: Any] = ["event": "experimentCASDiagnostic", "savedCount": saved.count,
                                     "rejectedCount": rejected.count, "rejectedCategories": rejectedCategories,
                                     "firstWriterSettings": Self.settings(first), "secondWriterSettings": Self.settings(second)]
        var data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        data.append(0x0A)
        try FileHandle.standardError.write(contentsOf: data)
    }
    private static func settings(_ value: TemporaryConnectionSettings?) -> [String: Any] {
        guard let value else { return ["observation": "unknown"] }
        return ["observation": "ownedQueueReadOnlyValueSnapshot", "busyMilliseconds": value.busyMilliseconds,
                "journal": value.journal, "synchronous": value.synchronous, "foreignKeys": value.foreignKeys]
    }

}

extension StorageExperiment {
    static func measureStaleAndCAS(_ store: ExperimentLease, current: ContentDocument, input: StorageExperimentInput,
                                   root: URL, library: LibraryID, evidence: inout StorageExperimentEvidence) throws -> ContentDocument {
        evidence.phase = "staleRejectedViaRealPort"; evidence.seconds = []
        for index in 0..<input.samples {
            try emit("operationStarted", evidence: evidence)
            let proposal = try recordProposal(current.owner, index: index)
            let start = now()
            do {
                try autoreleasepool {
                    _ = try store.applyCorpusDocument([], context: .init(owner: current.owner,
                        expectedRevision: StorageExperimentCorpus.revision, newRevision: current.revision), proposal: proposal)
                }
                throw TaskPersistenceError.unavailable
            } catch TaskPersistenceError.staleRevision { }
            sample(elapsed(start), evidence: &evidence); try emit("operationFinished", evidence: evidence)
            if evidence.status == "limited" { return current }
        }
        evidence.phase = "secondConnectionConstructor"; evidence.seconds = []
        try emit("operationStarted", evidence: evidence)
        let opening = now()
        let second = try autoreleasepool { try open(input, root: root, library: library) }
        defer { try? second.close() }
        sample(elapsed(opening), evidence: &evidence)
        evidence.secondWriterSettings = try checkedWriterSettings(second, input: input)
        try emit("operationFinished", evidence: evidence)
        if evidence.status == "limited" { return current }
        evidence.phase = "twoWriterCASIncludingVerification"; evidence.seconds = []
        try emit("operationStarted", evidence: evidence)
        let results = ExperimentWrites()
        let revision = ContentRevision(rawValue: StorageExperimentCorpus.id(200))
        let block = BodyBlockID(rawValue: StorageExperimentCorpus.id(30))
        let original = try current.text(at: .init(owner: current.owner.object, position: .block(block)))
        evidence.actualWriterSettings = try checkedWriterSettings(store, input: input)
        evidence.secondWriterSettings = try checkedWriterSettings(second, input: input)
        let firstSettings = try store.grdbStore?.readConnectionSettings()
        let secondSettings = try second.grdbStore?.readConnectionSettings()
        let proposals = try (0..<2).map { try recordProposal(current.owner, index: $0) }
        let start = now()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do {
                try autoreleasepool {
                    let target = index == 0 ? store : second
                    let mutation = try target.applyCorpusDocument([.replaceText(block, original + "\ncas=\(index)")],
                        context: .init(owner: current.owner, expectedRevision: current.revision, newRevision: revision), proposal: proposals[index])
                    guard case .changed(let changed) = mutation else { throw TaskPersistenceError.unavailable }
                    results.success(changed.document)
                }
            } catch { results.failure(error) }
        }
        try results.diagnose(first: firstSettings, second: secondSettings)
        evidence.casSavedCount = results.saved.count
        evidence.casRejectedCategories = results.rejected.map { String(describing: $0) }
        guard results.saved.count == 1, results.rejected == [.staleRevision], let saved = results.saved.first else {
            throw results.rejected == [.busy] ? StorageExperimentIssue.casBusy : StorageExperimentIssue.unexpectedCASOutcome
        }
        guard try store.documents.readDocument(current.owner) == saved,
              try second.documents.readDocument(current.owner) == saved else { throw TaskPersistenceError.corruptRecord }
        sample(elapsed(start), evidence: &evidence); try emit("operationFinished", evidence: evidence)
        return saved
    }
}
#endif
