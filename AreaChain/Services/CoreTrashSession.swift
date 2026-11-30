import ApplicationCore
import CoreContracts
import Foundation
import Observation

@MainActor @Observable
final class CoreTrashSession {
    private let port: any TrashReadPort
    private let library: LibraryID
    private(set) var query: TrashQuery?
    private(set) var items: [TrashListItem] = []
    private(set) var next: TrashCursor?
    private(set) var generation = UUID()
    private(set) var messageKey = "core.trash.ready"
    private(set) var work: Task<Void, Never>?
    var inspection: CoreTrashInspection?

    init(port: any TrashReadPort, library: LibraryID) {
        self.port = port
        self.library = library
    }

    func load(_ query: TrashQuery, more: Bool = false, onSuccess: (() -> Void)? = nil) {
        let after = more ? next : nil
        guard !more || (query == self.query && after != nil && work == nil) else { return }
        work?.cancel()
        let job = UUID()
        generation = job
        if !more {
            items = []; next = nil
            self.query = query
        }
        messageKey = "core.trash.loading"
        let port = port
        work = Task { [weak self] in
            do {
                let page = try await Task.detached { try port.readTrashPage(query, limit: 40, scanLimit: 160, after: after) }.value
                guard let self, generation == job, !Task.isCancelled else { return }
                let combined = self.items + page.items
                guard page.items.count <= 40, Set(combined.map(\.tombstone.object)).count == combined.count,
                      page.items.allSatisfy({ $0.tombstone.object.library == self.library && (query.kind == nil || query.kind == $0.kind) }),
                      page.next == nil || page.next != after else { throw TrashReadError.invalidQuery }
                items = combined; next = page.next; messageKey = "core.trash.ready"; work = nil
                onSuccess?()
            } catch {
                guard let self, generation == job, !Task.isCancelled else { return }
                next = nil; work = nil
                messageKey = error as? TrashReadError == .staleCursor ? "core.trash.stale" : "core.trash.failed"
            }
        }
    }

    func read(_ target: TrashTarget) throws -> TrashListItem {
        let value = try port.readTrashTarget(target)
        guard value.tombstone.object.library == library else { throw TrashReadError.missingTombstone }
        switch target {
        case .object(let object, let kind):
            guard value.tombstone.object == object, kind.map({ value.kind == $0 }) != false else { throw TrashReadError.missingTombstone }
        case .name(_, let kind): guard value.kind == kind else { throw TrashReadError.missingTombstone }
        }
        return value
    }

    func refresh() {
        if let query { load(query) }
    }

    func retire() {
        work?.cancel()
        work = nil; generation = UUID(); inspection = nil
    }
}

enum CoreTrashPresentationKey: Equatable {
    case document(ObjectIdentifier), resource(UUID), bookmark(UUID), collection(UUID), tag(UUID)
}

struct CoreTrashInspection {
    let id = UUID()
    let subject: TrashListItem
    let presentation: CoreTrashPresentationKey
    let page: WorkspaceTab
    let tabGeneration: UUID
    let queryGeneration: UUID
    let documentPort: UUID
}

@MainActor
struct CoreTrashMoreTicket {
    let session: CoreTrashSession
    let query: TrashQuery
    let cursor: TrashCursor
    let generation: UUID
    let navigation: UUID
    let documentPort: UUID

    init?(session: CoreTrashSession, workspace: CoreWorkspaceSession) {
        guard let query = session.query, let cursor = session.next else { return nil }
        self.session = session; self.query = query; self.cursor = cursor
        generation = session.generation; navigation = workspace.navigation.tabGeneration
        documentPort = workspace.tasks.documentPortGeneration
    }

    func matches(_ workspace: CoreWorkspaceSession) -> Bool {
        workspace.trash === session && session.generation == generation && session.query == query && session.next == cursor &&
            workspace.tasks.documentEditingAvailable && workspace.tasks.documentPortGeneration == documentPort &&
            workspace.navigation.selectedTab == .trash && workspace.navigation.tabGeneration == navigation
    }
}

@MainActor
struct CoreTrashRowTicket {
    let item: TrashListItem
    let session: CoreTrashSession
    let generation: UUID
    let navigation: UUID
    let documentPort: UUID

    init(item: TrashListItem, session: CoreTrashSession, workspace: CoreWorkspaceSession) {
        self.item = item; self.session = session; generation = session.generation
        navigation = workspace.navigation.tabGeneration; documentPort = workspace.tasks.documentPortGeneration
    }

    func matches(_ workspace: CoreWorkspaceSession) -> Bool {
        workspace.trash === session && session.generation == generation &&
            workspace.tasks.documentEditingAvailable && workspace.tasks.documentPortGeneration == documentPort &&
            workspace.navigation.selectedTab == .trash && workspace.navigation.tabGeneration == navigation && session.items.contains(item)
    }
}

extension CoreWorkspaceSession {
    func installCatalogQueries(_ source: any DocumentObjectPersistencePort) {
        installTags(source as? any TagPersistencePort)
        trash?.retire()
        trash = (source as? any TrashReadPort).map { .init(port: $0, library: library) }
        if trash != nil {
            registry.register(CoreTrashOperation.allCases.map { CoreTrashAction($0, workspace: self) })
        } else {
            for operation in CoreTrashOperation.allCases { registry.unregister(operation.identity) }
        }
    }
}
