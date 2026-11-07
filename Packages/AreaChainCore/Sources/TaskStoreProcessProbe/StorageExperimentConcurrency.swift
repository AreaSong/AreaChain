#if os(macOS)
import ApplicationCore
import CoreContracts
import Dispatch
import Domain
import Foundation

private final class ExperimentWrites: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var saved: [ContentDocument] = []
    private(set) var rejected: [TaskPersistenceError] = []
    func success(_ value: ContentDocument) { lock.lock(); defer { lock.unlock() }; saved.append(value) }
    func failure(_ error: Error) { lock.lock(); defer { lock.unlock() }; rejected.append(error as? TaskPersistenceError ?? .unavailable) }
}

extension StorageExperiment {
    static func measureStaleAndCAS(_ store: ExperimentLease, current: ContentDocument, input: StorageExperimentInput,
                                   root: URL, library: LibraryID, evidence: inout StorageExperimentEvidence) throws -> ContentDocument {
        evidence.phase = "staleRejectedViaRealPort"; evidence.seconds = []
        for _ in 0..<input.samples {
            try emit("operationStarted", evidence: evidence)
            let start = now()
            do {
                _ = try store.documents.applyDocument([], context: .init(owner: current.owner,
                    expectedRevision: StorageExperimentCorpus.revision, newRevision: current.revision))
                throw TaskPersistenceError.unavailable
            } catch TaskPersistenceError.staleRevision { }
            sample(elapsed(start), evidence: &evidence); try emit("operationFinished", evidence: evidence)
            if evidence.status == "limited" { return current }
        }
        evidence.phase = "secondConnectionConstructor"; evidence.seconds = []
        try emit("operationStarted", evidence: evidence)
        let opening = now()
        let second = try open(input.engine, root: root, library: library)
        defer { try? second.close() }
        sample(elapsed(opening), evidence: &evidence); try emit("operationFinished", evidence: evidence)
        if evidence.status == "limited" { return current }
        evidence.phase = "twoWriterCASIncludingVerification"; evidence.seconds = []
        try emit("operationStarted", evidence: evidence)
        let results = ExperimentWrites()
        let revision = ContentRevision(rawValue: StorageExperimentCorpus.id(200))
        let block = BodyBlockID(rawValue: StorageExperimentCorpus.id(30))
        let original = try current.text(at: .init(owner: current.owner.object, position: .block(block)))
        let start = now()
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            do {
                let target = index == 0 ? store : second
                let mutation = try target.documents.applyDocument([.replaceText(block, original + "\ncas=\(index)")],
                    context: .init(owner: current.owner, expectedRevision: current.revision, newRevision: revision))
                guard case .changed(let changed) = mutation else { throw TaskPersistenceError.unavailable }
                results.success(changed.document)
            } catch { results.failure(error) }
        }
        guard results.saved.count == 1, results.rejected == [.staleRevision], let saved = results.saved.first,
              try store.documents.readDocument(current.owner) == saved,
              try second.documents.readDocument(current.owner) == saved else { throw TaskPersistenceError.corruptRecord }
        sample(elapsed(start), evidence: &evidence); try emit("operationFinished", evidence: evidence)
        return saved
    }
}
#endif
