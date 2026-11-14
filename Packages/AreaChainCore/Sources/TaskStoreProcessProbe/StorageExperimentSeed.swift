#if os(macOS)
import ApplicationCore
import CoreContracts
import Foundation

struct StorageGeneratedCorpus {
    let library: LibraryID
    let start: UInt64
    let fingerprints: [StorageCorpusFingerprint]
}

extension StorageExperiment {
    static func generate(_ input: StorageExperimentInput, root: URL, library: LibraryID, start: UInt64,
                         evidence: inout StorageExperimentEvidence) throws -> StorageGeneratedCorpus? {
        evidence.phase = "generateAndEncodeInput"; evidence.seconds = []
        try emit("operationStarted", evidence: evidence)
        let generated = now()
        var fingerprints: [StorageCorpusFingerprint] = []
        var inputDigest = StorageCorpusDigest()
        for index in 0..<input.scale {
            let fingerprint = try autoreleasepool {
                let item = try StorageExperimentCorpus.item(index, library: library)
                let fingerprint = try StorageCorpusFingerprint(item)
                guard fingerprint.encodedBytes == item.payloadBytes else { throw TaskPersistenceError.corruptRecord }
                return fingerprint
            }
            fingerprints.append(fingerprint); inputDigest.append(fingerprint)
            evidence.payloadBytes += fingerprint.encodedBytes
            evidence.generated += 1
            if index % 1_000 == 999, try finishIfLimited(root, start: start, evidence: &evidence) { return nil }
        }
        evidence.generatedFingerprint = inputDigest.hex
        evidence.phase = "generateAndEncodeInput"; evidence.seconds = [elapsed(generated)]
        try emit("generationFinished", evidence: evidence)
        if evidence.seconds[0] > 30 {
            evidence.status = "limited"; evidence.limitReason = "generation30sSoft"
            try emit("experimentResult", evidence: evidence); return nil
        }
        return .init(library: library, start: start, fingerprints: fingerprints)
    }

    static func seed(_ input: StorageExperimentInput, corpus: StorageGeneratedCorpus, store: ExperimentLease, root: URL,
                     evidence: inout StorageExperimentEvidence) throws -> Bool {
        evidence.phase = "seedViaRealPorts"; evidence.seconds = []
        try emit("operationStarted", evidence: evidence)
        let seed = now()
        var seededDigest = StorageCorpusDigest()
        for index in 0..<input.scale {
            // Swift 值寿命不足以约束 Foundation 桥接临时对象；每项写入结束即排空。
            let itemStart = try autoreleasepool {
                let regenerate = now()
                let (item, fingerprint) = try autoreleasepool {
                    let item = try StorageExperimentCorpus.item(index, library: corpus.library)
                    let fingerprint = try StorageCorpusFingerprint(item)
                    guard fingerprint.matches(corpus.fingerprints[index]), fingerprint.encodedBytes == item.payloadBytes else {
                        throw TaskPersistenceError.corruptRecord
                    }
                    return (item, fingerprint)
                }
                evidence.seedRegenerationSeconds += elapsed(regenerate)
                seededDigest.append(fingerprint)
                let itemStart = now()
                try emit("operationStarted", evidence: evidence)
                if let task = item.task, let occurrence = item.occurrence { try store.tasks.createTask(task, occurrence: occurrence); evidence.tasks += 1 }
                try store.createCorpusDocument(item.document, metadata: recordMetadata(item.document, index: index))
                evidence.documents += 1; evidence.completed += 1
                evidence.seededPayloadBytes += fingerprint.encodedBytes
                evidence.records = evidence.documents - evidence.tasks; evidence.occurrences = evidence.tasks
                evidence.blocks = evidence.documents * 6; evidence.tables = evidence.documents
                evidence.cells = evidence.documents * 4; evidence.references = evidence.documents * 2
                evidence.seedAPICalls = evidence.tasks + evidence.documents
                return itemStart
            }
            if elapsed(itemStart) > 30 { evidence.status = "limited"; evidence.limitReason = "seedItem30sSoft" }
            evidence.seconds = [elapsed(seed)]
            evidence.seedWallExcludingRegenerationEstimate = max(0, elapsed(seed) - evidence.seedRegenerationSeconds)
            try emit("operationFinished", evidence: evidence)
            if try limited(root, start: corpus.start, evidence: &evidence) {
                evidence.seconds = [elapsed(seed)]; try emit("experimentResult", evidence: evidence); return false
            }
        }
        evidence.seededFingerprint = seededDigest.hex
        guard evidence.seededFingerprint == evidence.generatedFingerprint,
              evidence.seededPayloadBytes == evidence.payloadBytes else { throw TaskPersistenceError.corruptRecord }
        evidence.seconds = [elapsed(seed)]
        evidence.seedWallExcludingRegenerationEstimate = max(0, elapsed(seed) - evidence.seedRegenerationSeconds)
        try emit("operationFinished", evidence: evidence)
        return true
    }
}
#endif
