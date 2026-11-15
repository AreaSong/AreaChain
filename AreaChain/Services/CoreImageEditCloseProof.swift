import ApplicationCore
import CoreContracts
import Foundation

/// 仅确认当前图片上下文已耐久保存这一代命令原文，不确认命令执行，也不清共享输入。
@MainActor struct CoreImageEditCloseProof {
    private weak var owner: CoreImageEditSession?
    private let draftID: UUID
    private let source: ContentVersionRef
    private let stamp: ImageEditDraftStamp
    private let command: CoreCommandSubmission
    fileprivate init(owner: CoreImageEditSession, draft: CoreImageEditDraft, stamp: ImageEditDraftStamp, command: CoreCommandSubmission) {
        self.owner = owner; draftID = draft.id; source = draft.source; self.stamp = stamp; self.command = command
    }
    func matches(_ buffer: CoreCommandBuffer, library: LibraryID) -> Bool {
        guard CoreImageEditSession.ownsCommandInput(command.source), let owner, owner.library == library, owner.commandBuffer === buffer,
              !owner.isBusy, !owner.hasDraftPersistenceWork, owner.pendingReferences.isEmpty,
              owner.draftPersistence?.hasUnresolvedWrites == false,
              let draft = owner.activeDraft, draft.id == draftID, draft.source == source,
              source.object.library == library, stamp.reference.library == library,
              draft.reference == stamp.reference, draft.persisted?.stamp == stamp, draft.isDurable,
              let saved = draft.persisted?.body.command, saved.generation == command.generation,
              saved.text.utf8.elementsEqual(command.source.utf8) else { return false }
        return buffer.matches(command)
    }
}

extension CoreImageEditSession {
    var durableCommandCloseProof: CoreImageEditCloseProof? {
        guard let draft = activeDraft, let snapshot = draft.persisted, let saved = snapshot.body.command else { return nil }
        let proof = CoreImageEditCloseProof(owner: self, draft: draft, stamp: snapshot.stamp,
            command: .init(source: saved.text, generation: saved.generation))
        return proof.matches(commandBuffer, library: library) ? proof : nil
    }
}
