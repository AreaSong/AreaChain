import ApplicationCore
import CoreContracts
import Domain
import Foundation
import GRDB

extension TemporaryTaskStore: ClipboardRetentionPort {
    public func prepareClipboardRetention(_ input: ClipboardRetentionInput, bytes: any ResourceByteSource) throws -> ClipboardRetentionPreparation {
        try imageEditStore.prepareClipboard(input, bytes: bytes)
    }
    public func readClipboardRetention(_ reference: CommitRequestRef) throws -> ClipboardRetentionSnapshot? { try imageEditStore.readClipboard(reference) }
    public func listClipboardRetentions(observation: UUID? = nil, limit: Int, after: CommitRequestRef? = nil) throws -> ClipboardRetentionPage {
        try imageEditStore.clipboardPage(observation: observation, limit: limit, after: after)
    }
    public func publishClipboardRetention(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot> {
        guard let saved = try readClipboardRetention(reference) else {
            return try resolveClipboardRetention(reference) ?? .rejected(.unavailable)
        }
        if let outcome = saved.publication { return outcome }
        return try commitResource(saved.request)
    }
    public func resolveClipboardRetention(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? {
        try imageEditStore.resolve(reference, purpose: "clipboard")
    }
}
