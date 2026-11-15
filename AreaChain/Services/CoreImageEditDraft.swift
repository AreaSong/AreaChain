import ApplicationCore
import CoreContracts
import Domain
import Foundation
import Observation

struct CoreImageEditSubmission: Sendable {
    let id: UUID
    let draftID: UUID
    let generation: UUID
    let definition: ImageEditDefinition
    let baseline: ResourceSnapshot
    let draftStamp: ImageEditDraftStamp?
    init(id: UUID = UUID(), draftID: UUID, generation: UUID, definition: ImageEditDefinition, baseline: ResourceSnapshot,
         draftStamp: ImageEditDraftStamp? = nil) {
        self.id = id; self.draftID = draftID; self.generation = generation; self.definition = definition
        self.baseline = baseline; self.draftStamp = draftStamp
    }
}

/// 草稿引用固定输入；耐久草稿版本与正式资源savepoint分别确认，晚输入不能被旧回执替换。
@MainActor @Observable final class CoreImageEditDraft {
    let id = UUID()
    let reference: ImageEditDraftRef
    let source: ContentVersionRef
    let originalSize: ImagePixelSize
    private(set) var baseline: ResourceSnapshot
    private(set) var generation = UUID()
    private(set) var operations: [ImageEditOperation] = []
    private(set) var preview: CoreImageEditOutput?
    private(set) var fields: [ImageEditDraftField: String] = [:]
    private(set) var command: ImageEditDraftCommand?
    @ObservationIgnored var onInputChanged: (() -> Void)?
    private(set) var persisted: ImageEditDraftSnapshot?
    private var savedOperations: [ImageEditOperation] = []
    private var acknowledgedSubmissions: Set<UUID> = []
    private var acknowledgedGeneration = UUID()
    private var undoOperations: [[ImageEditOperation]] = []
    private var redoOperations: [[ImageEditOperation]] = []
    init(source: ContentVersionRef, originalSize: ImagePixelSize, baseline: ResourceSnapshot) throws {
        guard source.object == baseline.metadata.reference.object else { throw CoreImageEditError.invalidSource }
        self.reference = .init(library: source.object.library, draft: .fresh())
        self.source = source; self.originalSize = originalSize; self.baseline = baseline; acknowledgedGeneration = generation
        fields[.format] = "png"
    }
    init(restoring snapshot: ImageEditDraftSnapshot) {
        let body = snapshot.body
        reference = snapshot.reference; source = body.definition.source; originalSize = body.definition.originalSize
        baseline = body.baseline; generation = body.generation; operations = body.definition.operations
        savedOperations = body.history.publishedOperations; acknowledgedGeneration = body.publishedGeneration
        undoOperations = body.history.undoOperations; redoOperations = body.history.redoOperations
        fields = body.fields.values; command = body.command; persisted = snapshot
    }
    var isDirty: Bool { operations != savedOperations }
    var hasUnacknowledgedInput: Bool { generation != acknowledgedGeneration }
    var isDurable: Bool { (try? body()) == persisted?.body }
    var canUndo: Bool { !undoOperations.isEmpty }
    var canRedo: Bool { !redoOperations.isEmpty }
    func definition() throws -> ImageEditDefinition { try .init(source: source, originalSize: originalSize, operations: operations) }
    func body() throws -> ImageEditDraftBody {
        try .init(baseline: baseline, definition: definition(),
            history: .init(publishedOperations: savedOperations, undoOperations: undoOperations, redoOperations: redoOperations),
            generation: generation, publishedGeneration: acknowledgedGeneration, fields: .init(fields), command: command)
    }
    func snapshot() throws -> ImageEditDraftSnapshot {
        try .init(reference: reference, revision: .fresh(), body: body())
    }
    func acceptPersistence(_ value: ImageEditDraftSnapshot, expectedRevision: ImageEditDraftRevision?) throws {
        guard value.reference == reference, persisted?.revision == expectedRevision else { throw CoreImageEditError.invalidSource }
        // 仅推进已确认的耐久CAS；本机后来的操作、原文和代次保持原样。
        persisted = value
    }
    func field(_ key: ImageEditDraftField) -> String { fields[key] ?? "" }
    func setField(_ key: ImageEditDraftField, _ value: String) {
        guard !field(key).utf8.elementsEqual(value.utf8) else { return }
        fields[key] = value; changed(invalidatesPreview: false)
    }
    func captureCommand(_ submission: CoreCommandSubmission) {
        let value = ImageEditDraftCommand(text: submission.source, generation: submission.generation)
        guard command != value else { return }
        command = value; changed(invalidatesPreview: false)
    }
    func append(_ operation: ImageEditOperation) throws {
        _ = try ImageEditDefinition(source: source, originalSize: originalSize, operations: operations + [operation])
        undoOperations.append(operations); redoOperations = []; operations.append(operation); changed()
    }
    func undo() {
        guard let previous = undoOperations.popLast() else { return }
        redoOperations.append(operations); operations = previous; changed()
    }
    func redo() {
        guard let next = redoOperations.popLast() else { return }
        undoOperations.append(operations); operations = next; changed()
    }
    func submission() throws -> CoreImageEditSubmission {
        try .init(draftID: id, generation: generation, definition: definition(), baseline: baseline,
            draftStamp: isDurable ? persisted?.stamp : nil)
    }
    @discardableResult func acceptPreview(_ output: CoreImageEditOutput, submission: CoreImageEditSubmission) -> Bool {
        guard submission.draftID == id, submission.generation == generation, output.definition == submission.definition else { return false }
        preview = output; return true
    }
    func installMarker(from candidate: CoreImageEditDraft, expected: ImageEditDraftSnapshot) throws {
        guard reference == candidate.reference, persisted?.revision == expected.revision,
              baseline == expected.body.baseline,
              acknowledgedGeneration == expected.body.publishedGeneration,
              savedOperations == expected.body.history.publishedOperations, let confirmed = candidate.persisted else {
            throw CoreImageEditDraftFailure.conflict
        }
        baseline = candidate.baseline; savedOperations = candidate.savedOperations
        acknowledgedGeneration = candidate.acknowledgedGeneration; persisted = confirmed
    }
    func adoptOutputBaseline(_ output: ImageEditSnapshot, saved: ResourceSnapshot) throws {
        guard source == output.input.definition.source, let stamp = output.input.draftStamp, stamp.reference == reference,
              case .updateExisting(let expected, _, _) = output.input.target else { throw CoreImageEditDraftFailure.conflict }
        let marker = ImageEditDraftSavepoint(generation: acknowledgedGeneration, operations: savedOperations)
        let published = ImageEditDraftSavepoint(generation: stamp.generation, operations: output.input.definition.operations)
        guard marker == stamp.previousSavepoint || marker == published,
              baseline == expected || (baseline == saved && marker == published) else { throw CoreImageEditDraftFailure.conflict }
        // 前像仍相同才确认A；后来B的输入代次/操作/raw/command保留，已改变的marker不能由旧回执覆盖。
        baseline = saved; savedOperations = published.operations; acknowledgedGeneration = published.generation
    }
    func recoverExactSavepoint(_ output: ImageEditSnapshot, saved: ResourceSnapshot) throws {
        guard let stamp = output.input.draftStamp, persisted?.stamp == stamp, generation == stamp.generation,
              try definition() == output.input.definition else { throw CoreImageEditDraftFailure.conflict }
        let original: Bool
        switch output.input.target {
        case .updateExisting(let expected, _, _):
            guard baseline == expected else { throw CoreImageEditDraftFailure.conflict }; original = true
        case .createCopy: original = false
        }
        let submission = CoreImageEditSubmission(draftID: id, generation: stamp.generation,
            definition: output.input.definition, baseline: baseline, draftStamp: stamp)
        try acknowledge(saved, submission: submission, updatesOriginal: original)
    }
    func acknowledge(_ saved: ResourceSnapshot, submission: CoreImageEditSubmission, updatesOriginal: Bool) throws {
        guard submission.draftID == id, submission.definition.source == source else { throw CoreImageEditError.invalidSource }
        if acknowledgedSubmissions.contains(submission.id) { return }
        if updatesOriginal {
            guard saved.metadata.reference.object == source.object, baseline == submission.baseline else { throw CoreImageEditError.invalidSource }
            baseline = saved
        }
        acknowledgedSubmissions.insert(submission.id)
        savedOperations = submission.definition.operations; acknowledgedGeneration = submission.generation
        onInputChanged?()
    }
    private func changed(invalidatesPreview: Bool = true) {
        generation = UUID()
        if invalidatesPreview { preview = nil }
        onInputChanged?()
    }
}
