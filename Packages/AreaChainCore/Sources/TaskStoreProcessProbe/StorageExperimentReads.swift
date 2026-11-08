#if os(macOS)
import ApplicationCore
import Domain
import Foundation

extension StorageExperiment {
    static func measureReads(_ store: ExperimentLease, target: StorageCorpusItem, task: StorageCorpusItem,
                             input: StorageExperimentInput, evidence: inout StorageExperimentEvidence) throws {
        evidence.phase = "warmDocumentReadFreshContext"; evidence.seconds = []
        for _ in 0..<input.samples {
            try emit("operationStarted", evidence: evidence)
            let start = now()
            try autoreleasepool {
                guard try store.documents.readDocument(target.document.owner) == target.document else { throw TaskPersistenceError.corruptRecord }
            }
            sample(elapsed(start), evidence: &evidence); try emit("operationFinished", evidence: evidence)
            if evidence.status == "limited" { return }
        }
        guard let definition = task.task, let occurrence = task.occurrence else { throw TaskPersistenceError.missingObject }
        evidence.phase = "warmTaskDefinitionRead"; evidence.seconds = []
        for _ in 0..<input.samples {
            try emit("operationStarted", evidence: evidence)
            let start = now()
            try autoreleasepool {
                guard try store.tasks.readDefinition(definition.reference.object) == definition else { throw TaskPersistenceError.corruptRecord }
            }
            sample(elapsed(start), evidence: &evidence); try emit("operationFinished", evidence: evidence)
            if evidence.status == "limited" { return }
        }
        evidence.phase = "warmOccurrenceRead"; evidence.seconds = []
        for _ in 0..<input.samples {
            try emit("operationStarted", evidence: evidence)
            let start = now()
            try autoreleasepool {
                guard try store.tasks.readOccurrence(occurrence.reference) == occurrence else { throw TaskPersistenceError.corruptRecord }
            }
            sample(elapsed(start), evidence: &evidence); try emit("operationFinished", evidence: evidence)
            if evidence.status == "limited" { return }
        }
    }
}
#endif
