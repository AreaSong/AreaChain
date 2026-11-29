import ApplicationCore
import CoreContracts
import Domain
import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreFixedDocumentBoundaryTests {
    enum InvalidReply: CaseIterable, Sendable { case version, owner, position, locationOwner }

    @Test(arguments: InvalidReply.allCases)
    func badFixedReplyLeavesTheExistingPreviewAndUnsubmittedInputIntact(kind: InvalidReply) throws {
        let f = try CoreTaskSessionFixture(); defer { f.close() }
        let records = try CoreRecordSession(port: f.store, library: f.library, commandBuffer: f.session.commandBuffer)
        let target = try f.seed("Target"), present = try f.seed("Already open")
        let revision = target.document.revision.rawValue.uuidString
        let targetObject = target.definition.reference.object, otherObject = present.definition.reference.object
        let original = try f.store.readLocation(.fixed(target.document.version), position: .object)
        let other = try f.store.readLocation(.current(otherObject), position: .object)
        let mutation = try CoreTaskRequests.mutation(.edit, fields: ["title": "Target", "body": "Current body"], item: target, library: f.library)
        guard case .committed = try f.store.commit(.init(reference: f.request(), mutation: mutation)) else {
            Issue.record("当前正文没有更新"); return
        }
        let current = try f.store.readLocation(.current(targetObject), position: .object)
        let bad: LocatedDocumentSnapshot
        switch kind {
        case .version: bad = current
        case .owner: bad = .init(object: other.object, location: original.location)
        case .position: bad = .init(object: original.object, location: .init(owner: targetObject, position: .block(.fresh())))
        case .locationOwner: bad = .init(object: original.object, location: other.location)
        }
        let port = InvalidFixedDocumentPort(store: f.store, requested: target.document.version, reply: bad)
        let workspace = CoreWorkspaceSession(tasks: f.session, records: records, objects: port,
            navigation: WorkspaceNavigation(boardSelection: BoardSelection()))
        try #require(workspace.open(.current(otherObject), position: .object))
        let displayed = try #require(workspace.preview)
        records.creator.title = "Do not consume"
        let source = "/content open Target --owner task --version " + revision
        f.session.commandDraft = source
        #expect(!f.session.submitCommand())
        #expect(workspace.preview === displayed && records.creator.title == "Do not consume")
        #expect(f.session.commandDraft == source)
        #expect(workspace.messageKey == "content.reference.unavailable")
    }
}

private struct InvalidFixedDocumentPort: DocumentObjectPersistencePort {
    let store: TemporaryTaskStore
    let requested: ContentVersionRef
    let reply: LocatedDocumentSnapshot

    func readObjectDocument(_ reference: ObjectRef) throws -> ObjectDocumentSnapshot? {
        try store.readObjectDocument(reference)
    }

    func readLocation(_ target: ContentReference, position: BodyLocation.Position) throws -> LocatedDocumentSnapshot {
        if target == .fixed(requested) { return reply }
        return try store.readLocation(target, position: position)
    }

    func readBacklinks(to reference: ObjectRef) throws -> [RelationRef] {
        try store.readBacklinks(to: reference)
    }
}
