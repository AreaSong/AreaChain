import CoreContracts
import Domain

public enum TagPreparation {
    public static func apply(_ mutation: TagMutation, to baseline: TagStoredValue?) throws -> TagStoredValue {
        switch mutation {
        case .create(let value):
            guard baseline == nil, !value.isRecycled else { throw LibraryTagError.staleRevision }
            return .init(tag: value)
        case .rename(let edit):
            guard let baseline, baseline.tag.reference == edit.expected, baseline.membership == nil else { throw LibraryTagError.staleRevision }
            let renamed = try LibraryTag(reference: .init(object: edit.expected.object, revision: edit.newRevision),
                name: edit.name, isRecycled: baseline.tag.isRecycled)
            if renamed.name.utf8.elementsEqual(baseline.tag.name.utf8) { return baseline }
            guard edit.newRevision != edit.expected.revision else { throw LibraryTagError.staleRevision }
            return .init(tag: renamed)
        case .membership(let edit):
            return try changeMembership(edit, baseline: baseline)
        case .lifecycle(let edit):
            guard let baseline, baseline.tag.reference == edit.expected, baseline.membership == nil else { throw LibraryTagError.staleRevision }
            if baseline.tag.isRecycled == edit.isRecycled { return baseline }
            guard edit.newRevision != edit.expected.revision else { throw LibraryTagError.staleRevision }
            return .init(tag: try .init(reference: .init(object: edit.expected.object, revision: edit.newRevision),
                name: baseline.tag.name, isRecycled: edit.isRecycled))
        }
    }

    private static func changeMembership(_ edit: TagMembershipEdit, baseline: TagStoredValue?) throws -> TagStoredValue {
        let proposed = edit.proposed
        guard let baseline, baseline.tag.reference == edit.tag, proposed.tag == edit.tag.object,
              proposed.member.object.library == edit.tag.object.library,
              baseline.membership?.revision == edit.expectedRevision else { throw LibraryTagError.staleRevision }
        guard !baseline.tag.isRecycled else { throw LibraryTagError.unavailable }
        if let prior = baseline.membership {
            guard prior.tag == proposed.tag, prior.member == proposed.member, prior.id == proposed.id else { throw LibraryTagError.staleRevision }
            if prior.isLinked == proposed.isLinked { return baseline }
            guard proposed.revision != prior.revision else { throw LibraryTagError.staleRevision }
        } else if !proposed.isLinked { return baseline }
        return .init(tag: baseline.tag, membership: proposed)
    }
}
