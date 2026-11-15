import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum ImageEditDraftCoding {
    package static func encode(_ snapshot: ImageEditDraftSnapshot) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(StoredImageDraft(snapshot))
    }
    package static func snapshot(from data: Data) throws -> ImageEditDraftSnapshot {
        let snapshot = try StoreCoding.decode(StoredImageDraft.self, from: data).value()
        guard try encode(snapshot) == data else { throw TaskPersistenceError.corruptRecord }; return snapshot
    }
}
struct StoredImagePlan: Codable {
    let library: String, object: String, version: String
    let width: Int, height: Int, outputWidth: Int, outputHeight: Int
    let operations: [StoredImageOperation]
    init(_ definition: ImageEditDefinition) {
        library = definition.source.object.library.rawValue.uuidString; object = definition.source.object.object.rawValue.uuidString
        version = definition.source.contentRevision.rawValue.uuidString; width = definition.originalSize.width; height = definition.originalSize.height
        outputWidth = definition.outputSize.width; outputHeight = definition.outputSize.height
        operations = definition.operations.map(StoredImageOperation.init)
    }
    func value() throws -> ImageEditDefinition {
        let source = try ContentVersionRef(object: StoreCoding.object(library: library, object: object),
            contentRevision: .init(rawValue: StoreCoding.uuid(version)))
        let definition = try ImageEditDefinition(source: source, originalSize: .init(width: width, height: height),
            operations: operations.map { try $0.value() })
        guard definition.outputSize.width == outputWidth, definition.outputSize.height == outputHeight else { throw TaskPersistenceError.corruptRecord }
        return definition
    }
}
struct StoredImageDraftStamp: Codable {
    let library: String, draft: String, revision: String, generation: String
    let previousSavepoint: StoredImageDraftSavepoint?
    init(_ stamp: ImageEditDraftStamp, includePreviousSavepoint: Bool = true) {
        library = stamp.reference.library.rawValue.uuidString; draft = stamp.reference.draft.rawValue.uuidString
        revision = stamp.revision.rawValue.uuidString; generation = stamp.generation.uuidString
        previousSavepoint = includePreviousSavepoint ? StoredImageDraftSavepoint(stamp.previousSavepoint) : nil
    }
    func value() throws -> ImageEditDraftStamp {
        // 未发行旧prepared输入没有此前像时不能从当前草稿、UUID或时间猜出它。
        guard let previousSavepoint else { throw TaskPersistenceError.corruptRecord }
        return try makeStamp(previousSavepoint.value())
    }
    func snapshotIdentity(savedSavepoint: ImageEditDraftSavepoint) throws -> ImageEditDraftStamp {
        // 草稿body已保存同一savepoint；仅prepared stamp需额外携带冻结前像，避免body重复存两份。
        if let previousSavepoint, try previousSavepoint.value() != savedSavepoint { throw TaskPersistenceError.corruptRecord }
        return try makeStamp(savedSavepoint)
    }
    private func makeStamp(_ previous: ImageEditDraftSavepoint) throws -> ImageEditDraftStamp {
        try .init(reference: .init(library: .init(rawValue: StoreCoding.uuid(library)), draft: .init(rawValue: StoreCoding.uuid(draft))),
            revision: .init(rawValue: StoreCoding.uuid(revision)), generation: StoreCoding.uuid(generation), previousSavepoint: previous)
    }
}
struct StoredImageDraftSavepoint: Codable {
    let generation: String
    let operations: [StoredImageOperation]
    init(_ savepoint: ImageEditDraftSavepoint) {
        generation = savepoint.generation.uuidString; operations = savepoint.operations.map(StoredImageOperation.init)
    }
    func value() throws -> ImageEditDraftSavepoint {
        try .init(generation: StoreCoding.uuid(generation), operations: operations.map { try $0.value() })
    }
}
private struct StoredImageDraft: Codable {
    let stamp: StoredImageDraftStamp
    let baseline: Data
    let definition: StoredImagePlan
    let published: [StoredImageOperation], undo: [[StoredImageOperation]], redo: [[StoredImageOperation]]
    let publishedGeneration: String
    let fields: [String: String]
    let command: StoredImageCommand?
    init(_ snapshot: ImageEditDraftSnapshot) throws {
        let body = snapshot.body
        stamp = StoredImageDraftStamp(snapshot.stamp, includePreviousSavepoint: false); baseline = try ResourceSnapshotCoding.encode(body.baseline)
        definition = StoredImagePlan(body.definition); published = body.history.publishedOperations.map(StoredImageOperation.init)
        undo = body.history.undoOperations.map { $0.map(StoredImageOperation.init) }
        redo = body.history.redoOperations.map { $0.map(StoredImageOperation.init) }
        publishedGeneration = body.publishedGeneration.uuidString
        fields = Dictionary(uniqueKeysWithValues: body.fields.values.map { ($0.key.rawValue, $0.value) })
        command = body.command.map(StoredImageCommand.init)
    }
    func value() throws -> ImageEditDraftSnapshot {
        let published = try published.map { try $0.value() }
        let savedSavepoint = try ImageEditDraftSavepoint(generation: StoreCoding.uuid(publishedGeneration), operations: published)
        let stamp = try stamp.snapshotIdentity(savedSavepoint: savedSavepoint)
        var fields: [ImageEditDraftField: String] = [:]
        for (name, value) in self.fields {
            guard let key = ImageEditDraftField(rawValue: name) else { throw TaskPersistenceError.corruptRecord }; fields[key] = value
        }
        let history = try ImageEditDraftHistory(publishedOperations: published,
            undoOperations: undo.map { try $0.map { try $0.value() } }, redoOperations: redo.map { try $0.map { try $0.value() } })
        let body = try ImageEditDraftBody(baseline: ResourceSnapshotCoding.snapshot(from: baseline), definition: definition.value(), history: history,
            generation: stamp.generation, publishedGeneration: StoreCoding.uuid(publishedGeneration), fields: .init(fields), command: command?.value())
        return try .init(reference: stamp.reference, revision: stamp.revision, body: body)
    }
}
private struct StoredImageCommand: Codable {
    let text: String, generation: String
    init(_ command: ImageEditDraftCommand) { text = command.text; generation = command.generation.uuidString }
    func value() throws -> ImageEditDraftCommand { try .init(text: text, generation: StoreCoding.uuid(generation)) }
}
