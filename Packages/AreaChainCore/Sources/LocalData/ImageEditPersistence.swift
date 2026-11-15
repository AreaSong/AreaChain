import ApplicationCore
import CoreContracts
import Domain

extension TemporaryTaskStore: ImageEditPersistencePort {
    public func prepareImageEdit(_ input: ImageEditPreparationInput, bytes: any ResourceByteSource) throws -> ImageEditPreparation {
        try imageEditStore.prepareImage(input, source: bytes)
    }
    public func readImageEdit(_ reference: CommitRequestRef) throws -> ImageEditSnapshot? { try imageEditStore.readImage(reference) }
    public func readImageEditOutput(_ output: ContentVersionRef) throws -> ImageEditSnapshot? { try imageEditStore.readImage(output: output) }
    public func listImageEdits(limit: Int, after: CommitRequestRef? = nil) throws -> ImageEditPage { try imageEditStore.imagePage(limit: limit, after: after) }
    public func openImageEditOutput(_ reference: CommitRequestRef) throws -> ResourceVersionRead { try imageEditStore.open(reference, purpose: "imageEdit") }
    public func publishImageEdit(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot> {
        guard let saved = try readImageEdit(reference) else {
            return try resolveImageEdit(reference) ?? .rejected(.unavailable)
        }
        if let publication = saved.publication { return publication }
        return try commitResource(saved.request)
    }
    public func resolveImageEdit(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? {
        try imageEditStore.resolve(reference, purpose: "imageEdit")
    }
}

extension TemporaryTaskStore: ImageEditDraftPersistencePort {
    public func saveImageEditDraft(_ snapshot: ImageEditDraftSnapshot, expectedRevision: ImageEditDraftRevision?) throws -> ImageEditDraftWriteOutcome {
        try imageEditStore.saveDraft(snapshot, expected: expectedRevision)
    }
    public func readImageEditDraft(_ reference: ImageEditDraftRef) throws -> ImageEditDraftSnapshot? { try imageEditStore.readDraft(reference) }
    public func listImageEditDrafts(limit: Int, after: ImageEditDraftID? = nil) throws -> ImageEditDraftPage { try imageEditStore.draftPage(limit: limit, after: after) }
    public func removeImageEditDraft(_ request: ImageEditDraftRemoval) throws -> ImageEditDraftRemovalOutcome { try imageEditStore.removeDraft(request) }
}
