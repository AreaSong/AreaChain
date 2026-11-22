import CoreContracts
import Domain

public enum BookmarkPreparation {
    public static func apply(_ mutation: BookmarkMutation, current: BookmarkSnapshot?) throws -> BookmarkSnapshot {
        if case .create(let value) = mutation {
            guard current == nil else { throw BookmarkValidation.duplicateIdentity }
            guard !value.isRecycled, value.createdAt == value.modifiedAt else { throw BookmarkValidation.invalidMutation }
            return value
        }
        guard let current, current.reference.object == mutation.target else { throw BookmarkValidation.missing }
        switch mutation {
        case .create: throw BookmarkValidation.invalidMutation
        case .replace(let candidate, let expected):
            guard current.reference.revision == expected else { throw BookmarkValidation.staleRevision }
            guard !current.isRecycled else { throw BookmarkValidation.recycled }
            guard !candidate.isRecycled, candidate.createdAt == current.createdAt,
                  candidate.modifiedAt >= current.modifiedAt else { throw BookmarkValidation.invalidMutation }
            if candidate.hasSameText(as: current) { return current }
            guard candidate.reference.revision != expected else { throw BookmarkValidation.invalidMutation }
            return candidate
        case .setRecycled(let edit):
            guard current.reference.revision == edit.expected else { throw BookmarkValidation.staleRevision }
            if current.isRecycled == edit.recycled { return current }
            guard edit.revision != edit.expected, edit.modifiedAt >= current.modifiedAt else { throw BookmarkValidation.invalidMutation }
            return try .init(reference: .init(object: edit.object, revision: edit.revision), url: current.url, title: current.title,
                notes: current.notes, createdAt: current.createdAt, modifiedAt: edit.modifiedAt, isRecycled: edit.recycled)
        }
    }
}

public struct BookmarkStoredResult: Equatable, Sendable {
    public let request: LocalBookmarkRequest
    public let baseline: BookmarkSnapshot?
    public let output: BookmarkSnapshot
    public let commitID: CommitID?

    public init(request: LocalBookmarkRequest, baseline: BookmarkSnapshot?, output: BookmarkSnapshot, commitID: CommitID?) throws {
        guard request.mutation.target.library == request.reference.library,
              try BookmarkPreparation.apply(request.mutation, current: baseline) == output,
              (baseline != output) == (commitID != nil) else { throw BookmarkValidation.invalidMutation }
        self.request = request; self.baseline = baseline; self.output = output; self.commitID = commitID
    }

    public var outcome: CommitOutcome<BookmarkSnapshot> {
        if let commitID { return .alreadyCommitted(.init(request: request.reference, commit: commitID, output: output)) }
        return .noChange(.init(request: request.reference, output: output))
    }
}
