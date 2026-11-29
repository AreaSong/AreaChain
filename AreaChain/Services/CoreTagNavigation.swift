import ApplicationCore
import CoreContracts
import Domain
import Foundation

struct CoreTagMemberReturn {
    let id: UUID
    let tag: ObjectRef
    let member: TagMemberRef
    let tabGeneration: UUID
    let loadedMembers: Int
}

extension CoreWorkspaceSession {
    var tagMemberReturn: CoreTagMemberReturn? {
        guard let tags, let value = tags.memberReturn, value.tabGeneration == navigation.tabGeneration,
              value.tag == tags.current?.reference.object,
              currentTagMember(value.member.kind) == value.member.object || preview?.object.owner.object == value.member.object else { return nil }
        return value
    }

    func returnToTag(_ id: UUID?, command: CoreCommandSubmission?) throws -> CoreCommandResult {
        guard let tags, let ticket = tagMemberReturn, id.map({ $0 == ticket.id }) ?? true else { throw LibraryTagError.unavailable }
        guard let tag = try tags.port.readTag(.reference(ticket.tag)), !tag.isRecycled else { throw LibraryTagError.unavailable }
        try tags.find(ticket.tag, expected: tag.reference, restoreDepth: ticket.loadedMembers)
        tags.memberReturn = nil; tags.memberNavigation = UUID()
        dismissPreview(); navigation.selectedTab = .tags
        acknowledgeTagNavigation(command)
        return .init(success: true, messageKey: "core.tags.ready")
    }

    func openTaggedMember(_ input: CoreTagInput, command: CoreCommandSubmission?) throws -> CoreCommandResult {
        guard let tags, let tag = input.tag, let member = input.member,
              input.display.map({ $0 == tags.displayGeneration && navigation.selectedTab == .tags }) ?? true,
              let verified = try tags.port.readTaggedMember(tag.reference, member: member),
              input.observedEdge.map({ $0 == verified.relationship }) ?? true,
              input.memberRevision.map({ $0 == verified.object }) ?? true else { throw LibraryTagError.staleRevision }
        if tags.current?.reference != tag.reference || tags.memberResult != nil {
            try tags.find(tag.reference.object, expected: tag.reference)
        }
        let run = UUID(); tags.memberNavigation = run
        if member.kind == .collection {
            try openTaggedCollection(tag, member: verified, run: run, command: command)
            return .init(success: true, messageKey: "collections.processing")
        }
        try openTaggedObject(verified, tag: tag)
        rememberTagReturn(tag.reference.object, member: member, id: run)
        acknowledgeTagNavigation(command)
        return .init(success: true, messageKey: "core.tags.ready")
    }

    private func openTaggedObject(_ value: TagMember, tag: LibraryTag) throws {
        let member = value.relationship.member
        switch member.kind {
        case .task:
            do {
                if tasks.definitions.isAvailable {
                    let content = try tasks.definitions.read(.definition(member.object), library: library)
                    guard content.definition.reference == value.object else { throw LibraryTagError.staleRevision }
                    if content.definition.kind == .repeating {
                        guard try tags?.port.readTaggedMember(tag.reference, member: member) == value,
                              tasks.invoke(.open, input: .init(expectedDefinition: value.object, definitionContent: content)) else {
                            throw LibraryTagError.staleRevision
                        }
                        dismissPreview(); navigation.selectedTab = .allItems
                        return
                    }
                }
                let item = try tasks.readTarget(.definition(member.object))
                guard item.definition.reference == value.object,
                      tasks.invoke(.open, input: .init(snapshot: item, expectedDefinition: value.object)) else {
                    throw LibraryTagError.staleRevision
                }
                dismissPreview(); navigation.selectedTab = .allItems
            } catch TaskTargetLookupError.ambiguousDefinition {
                throw LibraryTagError.unavailable
            }
        case .record:
            guard records.open(member.object, expected: value.object), records.editing == member.object else { throw LibraryTagError.unavailable }
            dismissPreview(); navigation.selectedTab = .diary
        case .resource:
            guard resources?.open(member.object, expected: value.object) == true, resources?.editing == member.object else {
                throw LibraryTagError.unavailable
            }
            dismissPreview(); navigation.selectedTab = .attachments
        case .bookmark:
            guard let bookmarks else { throw LibraryTagError.unavailable }
            let bookmark = try bookmarks.current(member.object)
            guard bookmark.reference == value.object else { throw LibraryTagError.staleRevision }
            try bookmarks.open(bookmark)
            dismissPreview(); navigation.selectedTab = .bookmarks
        case .collection: throw LibraryTagError.unavailable
        }
    }

    private func openTaggedCollection(_ tag: LibraryTag, member: TagMember, run: UUID, command: CoreCommandSubmission?) throws {
        guard let tags, let collections else { throw LibraryTagError.unavailable }
        let origin = navigation.tabGeneration, display = tags.displayGeneration, mount = tags.portGeneration
        let source = search?.source
        try collections.open(.reference(member.object.object), expected: member.object,
            beforePresent: { [weak self, weak tags] in
                guard let self, let tags, self.tags === tags, tags.memberNavigation == run, tags.displayGeneration == display,
                      tags.portGeneration == mount, self.navigation.tabGeneration == origin, self.search?.source == source,
                      command.map(tags.buffer.matches) ?? true,
                      try tags.port.readTaggedMember(tag.reference, member: member.relationship.member) == member else {
                    throw LibraryTagError.staleRevision
                }
                self.dismissPreview(); self.navigation.selectedTab = .collections
                self.rememberTagReturn(tag.reference.object, member: member.relationship.member, id: run)
            }, stillPresented: { [weak self] in self?.tagMemberReturn?.id == run })
        if let command, let work = collections.work {
            Task { [weak self] in
                await work.value
                guard let self, self.tagMemberReturn?.id == run else { return }
                self.acknowledgeTagNavigation(command)
            }
        }
    }

    private func rememberTagReturn(_ tag: ObjectRef, member: TagMemberRef, id: UUID) {
        if let tags {
            tags.memberReturn = .init(id: id, tag: tag, member: member, tabGeneration: navigation.tabGeneration,
                loadedMembers: tags.shownMembers.count)
        }
    }

    private func acknowledgeTagNavigation(_ command: CoreCommandSubmission?) {
        guard let command, let tags, tags.buffer.matches(command) else { return }
        if let source = tags.searchReturn, search?.snapshot?.id == source, let query = search?.query {
            restoreSearchInput(query.text)
        } else { tags.buffer.acknowledge(command) }
    }
}
