#if os(macOS)
import ApplicationCore
import CoreContracts
import CoreDataCandidate
import Darwin
import Dispatch
import Domain
import Foundation
import LocalData

struct StorageExperimentEvidence: Encodable {
    let engine: String
    let requested: Int
    var completed = 0
    var tasks = 0
    var records = 0
    var occurrences = 0
    var documents = 0
    var blocks = 0
    var tables = 0
    var cells = 0
    var references = 0
    var seedAPICalls = 0
    var payloadBytes = 0
    var diskBytes: Int64 = 0
    var phase = "start"
    var seconds: [Double] = []
    var status = "running"
    var limitReason: String?
    var peakResidentBytes: Int64 = 0
}

struct ExperimentLease: Sendable {
    let tasks: any TaskPersistencePort
    let documents: any DocumentPersistencePort
    let close: @Sendable () throws -> Void
}

enum StorageExperiment {
    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    static func elapsed(_ start: UInt64) -> Double { Double(now() - start) / 1_000_000_000 }

    static func run(_ input: StorageExperimentInput, root: URL, library: LibraryID) throws {
        guard (1...100_000).contains(input.scale), input.samples == 5, input.seed == 7_341 else { throw TaskPersistenceError.invalidOccurrence }
        let start = now()
        var evidence = StorageExperimentEvidence(engine: input.engine.rawValue, requested: input.scale)
        try emit("experimentStarted", evidence: evidence)
        let generated = now()
        let corpus = try (0..<input.scale).map { try StorageExperimentCorpus.item($0, library: library) }
        evidence.phase = "generateAndEncodeInput"; evidence.seconds = [elapsed(generated)]
        evidence.payloadBytes = corpus.reduce(0) { $0 + $1.payloadBytes }
        try emit("generationFinished", evidence: evidence)
        evidence.phase = "initialConstructorNewStore"; evidence.seconds = []
        try emit("operationStarted", evidence: evidence)
        let opening = now()
        let store = try open(input.engine, root: root, library: library)
        defer { try? store.close() }
        sample(elapsed(opening), evidence: &evidence); try emit("operationFinished", evidence: evidence)
        if try finishIfLimited(root, start: start, evidence: &evidence) { return }
        evidence.phase = "seedViaRealPorts"; evidence.seconds = []
        try emit("operationStarted", evidence: evidence)
        let seed = now()
        for item in corpus {
            let itemStart = now()
            try emit("operationStarted", evidence: evidence)
            if let task = item.task, let occurrence = item.occurrence { try store.tasks.createTask(task, occurrence: occurrence); evidence.tasks += 1 }
            try store.documents.createDocument(item.document)
            evidence.documents += 1; evidence.completed += 1
            evidence.records = evidence.documents - evidence.tasks; evidence.occurrences = evidence.tasks
            evidence.blocks = evidence.documents * 6; evidence.tables = evidence.documents
            evidence.cells = evidence.documents * 4; evidence.references = evidence.documents * 2
            evidence.seedAPICalls = evidence.tasks + evidence.documents
            if elapsed(itemStart) > 30 { evidence.status = "limited"; evidence.limitReason = "seedItem30sSoft" }
            evidence.seconds = [elapsed(seed)]; try emit("operationFinished", evidence: evidence)
            if try limited(root, start: start, evidence: &evidence) {
                evidence.seconds = [elapsed(seed)]; try emit("experimentResult", evidence: evidence); return
            }
        }
        evidence.seconds = [elapsed(seed)]; try emit("operationFinished", evidence: evidence)
        guard !corpus.isEmpty else { throw TaskPersistenceError.missingObject }
        let target = corpus[min(1, corpus.count - 1)]
        try measureReads(store, target: target, task: corpus[0], input: input, evidence: &evidence)
        if try finishIfLimited(root, start: start, evidence: &evidence) { return }
        let updated = try measureUpdates(store, target: target.document, input: input, evidence: &evidence)
        if try finishIfLimited(root, start: start, evidence: &evidence) { return }
        let final = try measureStaleAndCAS(store, current: updated, input: input, root: root, library: library, evidence: &evidence)
        if try finishIfLimited(root, start: start, evidence: &evidence) { return }
        try store.close()
        evidence.phase = "reopenConstructorOnlyOSCacheRetained"; evidence.seconds = []
        try emit("operationStarted", evidence: evidence)
        for _ in 0..<input.samples {
            try emit("operationStarted", evidence: evidence)
            let sample = now()
            let reopened = try open(input.engine, root: root, library: library)
            self.sample(elapsed(sample), evidence: &evidence)
            guard try reopened.documents.readDocument(final.owner) == final else { throw TaskPersistenceError.corruptRecord }
            try reopened.close(); try emit("operationFinished", evidence: evidence)
            if try finishIfLimited(root, start: start, evidence: &evidence) { return }
        }
        try emit("operationFinished", evidence: evidence)
        _ = try limited(root, start: start, evidence: &evidence)
        if evidence.status == "running" { evidence.status = "passed" }
        evidence.phase = "complete"; try emit("experimentResult", evidence: evidence)
    }

    private static func measureUpdates(_ store: ExperimentLease, target: ContentDocument, input: StorageExperimentInput,
                                       evidence: inout StorageExperimentEvidence) throws -> ContentDocument {
        var current = target
        evidence.phase = "changedDocumentViaRealPort"; evidence.seconds = []
        try emit("operationStarted", evidence: evidence)
        for index in 0..<input.samples {
            try emit("operationStarted", evidence: evidence)
            let revision = ContentRevision(rawValue: StorageExperimentCorpus.id(80 + index))
            let text = try target.text(at: .init(owner: target.owner.object, position: .block(.init(rawValue: StorageExperimentCorpus.id(30)))))
            let edit = DocumentEdit.replaceText(.init(rawValue: StorageExperimentCorpus.id(30)), text + "\nedit=\(index)")
            let sample = now()
            let result = try store.documents.applyDocument([edit], context: .init(owner: target.owner,
                expectedRevision: current.revision, newRevision: revision))
            self.sample(elapsed(sample), evidence: &evidence)
            guard case .changed(let changed) = result, changed.document.revision == revision else { throw TaskPersistenceError.corruptRecord }
            current = changed.document
            try emit("operationFinished", evidence: evidence)
            if evidence.status == "limited" { return current }
        }
        try emit("operationFinished", evidence: evidence)
        evidence.phase = "noChangeViaRealPort"; evidence.seconds = []
        for _ in 0..<input.samples {
            try emit("operationStarted", evidence: evidence)
            let sample = now()
            guard try store.documents.applyDocument([], context: .init(owner: current.owner,
                expectedRevision: current.revision, newRevision: current.revision)) == .noChange(current) else { throw TaskPersistenceError.corruptRecord }
            self.sample(elapsed(sample), evidence: &evidence)
            try emit("operationFinished", evidence: evidence)
            if evidence.status == "limited" { return current }
        }
        try emit("operationFinished", evidence: evidence)
        return current
    }

    static func open(_ engine: StorageExperimentInput.Engine, root: URL, library: LibraryID) throws -> ExperimentLease {
        switch engine {
        case .grdb:
            let store = try TemporaryTaskStore(temporaryRoot: root, scope: .init(library: library))
            return .init(tasks: store, documents: store, close: { try store.close() })
        case .coreData:
            let store = try TemporaryCoreDataTaskStore(temporaryRoot: root, scope: .init(library: library))
            return .init(tasks: store, documents: store, close: { try store.close() })
        }
    }

    private static func limited(_ root: URL, start: UInt64, evidence: inout StorageExperimentEvidence) throws -> Bool {
        var bytes: Int64 = 0
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        while let url = enumerator?.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isSymbolicLink != true else { throw TaskPersistenceError.invalidLocation }
            if values.isRegularFile == true { bytes += Int64(values.fileSize ?? 0) }
        }
        evidence.diskBytes = bytes
        var usage = rusage(); _ = getrusage(RUSAGE_SELF, &usage); evidence.peakResidentBytes = Int64(usage.ru_maxrss)
        let free = (try FileManager.default.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        if elapsed(start) > 180 { evidence.limitReason = "elapsed180sSoft" }
        if evidence.diskBytes > 2_147_483_648 { evidence.limitReason = "temporary2GiB" }
        if free < 8_589_934_592 { evidence.limitReason = "reserve8GiB" }
        if evidence.limitReason != nil { evidence.status = "limited"; return true }
        return false
    }

    static func sample(_ seconds: Double, evidence: inout StorageExperimentEvidence) {
        evidence.seconds.append(seconds)
        if seconds > 30 { evidence.status = "limited"; evidence.limitReason = "operation30sSoft" }
    }

    private static func finishIfLimited(_ root: URL, start: UInt64, evidence: inout StorageExperimentEvidence) throws -> Bool {
        if try limited(root, start: start, evidence: &evidence) { try emit("experimentResult", evidence: evidence); return true }
        return false
    }

    static func emit(_ name: String, evidence: StorageExperimentEvidence) throws {
        try ProbeEvent(event: name, pid: getpid(), experiment: evidence).emit()
    }
}
#endif
