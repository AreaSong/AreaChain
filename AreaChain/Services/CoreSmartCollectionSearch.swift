import ApplicationCore
import CoreContracts
import Domain
import Foundation

/// 将原查询会话固定到一笔已读的集合修订。存储层仍在同一事务重查集合和命中。
private struct SavedCollectionSearchPort: ContentSearchPort {
    let port: any CollectionSearchPort
    let collection: ObjectRevisionRef
    let criteria: ContentSearchQuery

    func search(_ request: ContentSearchRequest, cancellation: ContentSearchCancellation) throws -> ContentSearchSnapshot {
        guard request.query == criteria else { throw ContentSearchError.queryMismatch }
        let result = try port.searchCollection(collection, budget: request.budget, cancellation: cancellation)
        guard result.collection == collection, result.search.query == criteria else { throw ContentSearchError.queryMismatch }
        return result.search
    }
    func searchPage(_ snapshot: ContentSearchSnapshot, after cursor: ContentSearchCursor, limit: Int) throws -> ContentSearchPage {
        try port.collectionSearchPage(bound(snapshot), after: cursor, limit: limit)
    }
    func openSearchHit(_ snapshot: ContentSearchSnapshot, object: ObjectRef, location: ContentSearchLocation) throws -> ContentSearchOpened {
        try port.openCollectionSearchHit(bound(snapshot), object: object, location: location)
    }
    func verifySearchHit(_ snapshot: ContentSearchSnapshot, object: ObjectRef, location: ContentSearchLocation) throws {
        try port.verifyCollectionSearchHit(bound(snapshot), object: object, location: location)
    }
    private func bound(_ snapshot: ContentSearchSnapshot) throws -> CollectionSearchSnapshot {
        guard snapshot.query == criteria else { throw ContentSearchError.queryMismatch }
        return .init(collection: collection, search: snapshot)
    }
}

@MainActor final class CoreSmartCollectionSearch {
    let snapshot: CollectionSnapshot
    let session: CoreSearchSession
    init(_ snapshot: CollectionSnapshot, port: any CollectionSearchPort, criteria: ContentSearchQuery,
         objects: any DocumentObjectPersistencePort) {
        self.snapshot = snapshot
        session = .init(port: SavedCollectionSearchPort(port: port, collection: snapshot.reference, criteria: criteria),
            objects: objects, library: snapshot.reference.object.library)
    }
}

struct CoreSmartCollectionReturn {
    let id: UUID
    let collection: ObjectRef
    let object: ObjectRef
    let tab: UUID
    let presentation: SmartPresentation
    let mount: UUID
}

enum SmartPresentation: Equatable {
    case resource(UUID), document(ObjectIdentifier), metadata(UUID), taskEditor(UUID), recordEditor(UUID), bookmark(UUID)
}

extension CoreCollectionsSession {
    var supportsSmartCollections: Bool { port is any CollectionSearchPort }
    func clearSmartSearch() {
        smartSearch?.session.clear()
        smartSearch = nil
    }
    func retireSmartSearch() {
        smartReload?.cancel(); smartReload = nil
        smartReturn = nil; smartMount = UUID()
        clearSmartSearch()
    }

    func finishSmartRefresh(_ command: CoreCommandSubmission?, stillPresented: (() -> Bool)?) async {
        guard let query = smartSearch?.session else { return }
        let job = query.operationID
        await query.pendingOperation?.value
        guard smartSearch?.session === query, query.operationID == job, stillPresented?() != false,
              command.map(buffer.matches) != false else { return }
        if let command, query.completedOperation == job { buffer.acknowledge(command) }
        feedback(query.phase.messageKey)
    }
}

extension CoreWorkspaceSession {
    func collectionSearchOpeningGuard(_ origin: CoreSearchSession, command: CoreCommandSubmission?) -> () -> Bool {
        guard let collections else { return { false } }
        let tab = navigation.tabGeneration, preview = previewIntentID, mount = collections.smartMount
        let source = origin.source, port = origin.portGeneration, buffer = tasks.commandBuffer
        let submitted = command ?? buffer.capture(buffer.text)
        return { [weak self, weak origin, weak collections] in
            guard let self, let origin, let collections else { return false }
            return self.search === origin && origin.portGeneration == port && origin.accepts(source) &&
                self.collections === collections && collections.smartMount == mount && self.navigation.tabGeneration == tab &&
                self.previewIntentID == preview && self.tasks.commandBuffer === buffer && buffer.matches(submitted)
        }
    }

    func presentOrdinarySearch(_ opened: ContentSearchOpened, incoming: [RelationRef], origin: CoreSearchSession?) async throws {
        if opened.hit.kind == .collection {
            guard let origin else { throw ContentSearchError.staleHit }
            try await presentCollectionSearch(opened, origin: origin)
        } else { try presentSearch(opened, incoming: incoming) }
    }

    private func presentCollectionSearch(_ opened: ContentSearchOpened, origin: CoreSearchSession) async throws {
        let hit = opened.hit
        guard opened.location == nil, hit.documentVersion == nil, hit.resourceVersion == nil,
              let collections, let snapshot = origin.snapshot else { throw ContentSearchError.staleHit }
        let source = origin.source, operation = origin.operationID, mount = collections.smartMount, port = origin.portGeneration
        let buffer = tasks.commandBuffer, submitted = buffer.capture(buffer.text)
        var tab = navigation.tabGeneration, preview = previewIntentID
        let current = { [weak self, weak origin, weak collections] in
            guard let self, let origin, let collections else { return false }
            return self.search === origin && origin.portGeneration == port && origin.operationID == operation && origin.accepts(source) &&
                self.collections === collections && collections.smartMount == mount && self.navigation.tabGeneration == tab &&
                self.previewIntentID == preview && self.tasks.commandBuffer === buffer && buffer.matches(submitted)
        }
        var presented = false
        var failure: Error?
        try collections.open(.reference(hit.object.object), expected: hit.object, beforePresent: { [weak self] in
            guard current() else { throw ContentSearchError.staleHit }
            try await origin.recheckFilteredHit(snapshot, object: hit.object.object)
            guard let self, current() else { throw ContentSearchError.staleHit }
            self.dismissPreview(); origin.dismissResultsForNavigation()
            self.navigation.selectedTab = .collections; tab = self.navigation.tabGeneration
            preview = self.previewIntentID
            presented = true
        }, stillPresented: current, onFailure: { failure = $0 })
        await collections.work?.value
        guard current() else { throw ContentSearchError.staleHit }
        if let failure {
            if case CoreCollectionFailure.invalidInput = failure { throw ContentSearchError.staleHit }
            throw failure
        }
        guard presented else { throw ContentSearchError.staleHit }
    }

    func installSmartCollectionObservers(_ collections: CoreCollectionsSession) {
        let mount = collections.smartMount
        let confirmed = { [weak self, weak collections] in
            guard let self, let collections, self.collections === collections, collections.smartMount == mount else { return }
            self.smartCollectionSourceChanged()
        }
        tasks.onConfirmedContentChange = confirmed
        records.onConfirmedContentChange = confirmed
        resources?.onConfirmedContentChange = confirmed
        bookmarks?.onConfirmedContentChange = confirmed
        tags?.onConfirmedContentChange = confirmed
    }
    var currentSmartReturn: CoreSmartCollectionReturn? {
        guard let collections, let ticket = collections.smartReturn, ticket.mount == collections.smartMount,
              ticket.tab == navigation.tabGeneration, ticket.presentation == smartPresentation(for: ticket.object) else { return nil }
        return ticket
    }

    private func smartPresentation(for object: ObjectRef) -> SmartPresentation? {
        if let resourcePreview, resourcePreview.reference.object == object { return .resource(resourcePreview.id) }
        if let preview, preview.object.owner.object == object { return .document(ObjectIdentifier(preview)) }
        if metadataPreview?.object.object == object { return .metadata(previewIntentID) }
        switch navigation.selectedTab {
        case .allItems where tasks.activeSharedDraft?.object == object: return .taskEditor(tasks.editorSelectionGeneration)
        case .diary where records.editing == object:
            return records.activeDraft.map { .recordEditor($0.id) }
        case .bookmarks where bookmarks?.editing == object:
            return bookmarks?.activeDraft.map { .bookmark($0.id) }
        default: return nil
        }
    }

    func searchSession(for source: CoreSearchSource) -> CoreSearchSession? {
        [search, collections?.smartSearch?.session].compactMap { $0 }.first { $0.accepts(source) }
    }

    func searchSession(for snapshot: ContentSearchSnapshot) -> CoreSearchSession? {
        [search, collections?.smartSearch?.session].compactMap { $0 }.first { $0.snapshot?.id == snapshot.id && $0.query == snapshot.query }
    }

    var representsOrdinaryPreviewSearch: Bool {
        currentSmartReturn == nil && (resourcePreview?.searchSource == nil || ordinaryResourceSearchSource != nil)
    }

    var resourcePreviewSearchSource: CoreSearchSource? { ordinaryResourceSearchSource ?? resourcePreview?.searchSource }

    var ordinaryResourceSearchSource: CoreSearchSource? {
        // A command hides ordinary results without replacing their logical snapshot.
        guard let displayed = resourcePreview?.searchSource, let source = search?.source,
              displayed.session == source.session, let snapshot = displayed.snapshot, source.snapshot == snapshot else { return nil }
        return source
    }

    func revealRecordFromWorkspace() {
        let ticket = currentSmartReturn
        dismissPreview()
        navigation.selectedTab = .diary
        if let ticket, records.editing == ticket.object { rememberSmartReturn(ticket.collection, object: ticket.object) }
    }

    func presentSmartCollection(_ value: CollectionSnapshot?, in collections: CoreCollectionsSession) {
        guard self.collections === collections else { return }
        collections.clearSmartSearch()
        guard let value, let criteria = value.query, let port = collections.port as? any CollectionSearchPort else { return }
        let visible = CoreSmartCollectionSearch(value, port: port, criteria: criteria, objects: objects)
        collections.smartSearch = visible
        let session = visible.session
        session.onOpen = { [weak self, weak collections, weak session] opened, incoming in
            guard let self, let collections, self.collections === collections, let session, collections.smartSearch?.session === session,
                  self.navigation.selectedTab == .collections else { throw ContentSearchError.staleHit }
            try self.presentSearch(opened, incoming: incoming, source: session.source)
            if opened.hit.kind != .resource { self.rememberSmartReturn(value.reference.object, object: opened.hit.object.object) }
        }
        session.awaitFilteredOpen = { [weak self, weak collections, weak session] hit in
            guard let self, let collections, self.collections === collections, let session, collections.smartSearch?.session === session else {
                throw ContentSearchError.staleHit
            }
            try await self.awaitFilteredResourcePresentation(hit)
            guard self.collections === collections, collections.smartSearch?.session === session else { throw ContentSearchError.staleHit }
            if hit.kind == .resource { self.rememberSmartReturn(value.reference.object, object: hit.object.object) }
        }
        if smartCollectionIsVisible(collections) {
            session.search(criteria, immediately: true)
        }
    }

    func smartCollectionSourceChanged() {
        guard let collections, let reference = collections.activeDraft?.baseline.reference,
              collections.activeDraft?.baseline.kind == .smart else { return }
        collections.clearSmartSearch()
        guard smartCollectionIsVisible(collections) else { return }
        let tab = navigation.tabGeneration, mount = collections.smartMount
        collections.smartReload?.cancel()
        collections.smartReload = Task { [weak self, weak collections] in
            guard let self, let collections else { return }
            await collections.work?.value
            guard !Task.isCancelled, self.smartCollectionIsVisible(collections), collections.smartMount == mount,
                  self.navigation.tabGeneration == tab, collections.editing == reference.object else { return }
            try? collections.open(.reference(reference.object), requiresSmart: true, beforePresent: { [weak self] in
                guard let self, self.smartCollectionIsVisible(collections), self.navigation.tabGeneration == tab,
                      collections.smartMount == mount, collections.editing == reference.object else { throw ContentSearchError.staleHit }
            })
        }
    }

    private func smartCollectionIsVisible(_ collections: CoreCollectionsSession) -> Bool {
        self.collections === collections && navigation.selectedTab == .collections && !hasPreview && search?.isPresented != true &&
            collections.inspectedTombstone == nil && collections.listMode == .active
    }

    func currentSmartSearch() throws -> CoreSmartCollectionSearch {
        guard let collections, let visible = collections.smartSearch, collections.editing == visible.snapshot.reference.object,
              collections.listMode == .active, collections.inspectedTombstone == nil,
              navigation.selectedTab == .collections, !hasPreview, search?.isPresented != true else { throw ContentSearchError.staleHit }
        return visible
    }

    func openCollectionTarget(_ lookup: CollectionTargetLookup?, source: CoreSearchSource? = nil,
                              command: CoreCommandSubmission?, refresh: Bool = false, keepsPage: Bool = false) throws {
        guard let collections else { throw CoreCollectionFailure.invalidInput }
        let visible = source != nil || lookup == nil ? try currentSmartSearch() : nil
        if let source, let visible {
            guard visible.session.accepts(source), lookup == nil || lookup == .reference(visible.snapshot.reference.object) else {
                throw ContentSearchError.staleHit
            }
        }
        let target = try lookup ?? .reference(currentSmartSearch().snapshot.reference.object)
        var tab = navigation.tabGeneration
        let mount = collections.smartMount, buffer = tasks.commandBuffer
        let input = command ?? buffer.capture(buffer.text)
        let stillCurrent = { [weak self, weak collections] in
            guard let self, let collections else { return false }
            return self.collections === collections && collections.smartMount == mount &&
                self.navigation.tabGeneration == tab && self.tasks.commandBuffer === buffer && buffer.matches(input)
        }
        try collections.open(target, command: command, requiresSmart: refresh, beforePresent: { [weak self] in
            guard let self, stillCurrent(), visible == nil || (try? self.currentSmartSearch()) === visible else {
                throw ContentSearchError.staleHit
            }
            if !keepsPage {
                self.dismissPreview()
                self.search?.dismissResultsForNavigation()
                self.navigation.selectedTab = .collections
                tab = self.navigation.tabGeneration
            }
        }, stillPresented: stillCurrent, waitForSmartResults: refresh)
    }

    func performSmartResult(_ operation: CoreCollectionOperation, input: CoreCollectionActionInput,
                            command: CoreCommandSubmission?) throws -> CoreCommandResult {
        let visible = try currentSmartSearch(), session = visible.session
        let work: Task<Void, Never>?
        if operation == .moreResults { work = session.loadMore(from: input.searchSource) }
        else if let object = input.searchResult {
            let tab = navigation.tabGeneration, mount = collections?.smartMount, source = session.source
            let buffer = tasks.commandBuffer, submitted = command ?? buffer.capture(buffer.text)
            work = session.open(object, location: input.searchLocation, from: input.searchSource) { [weak self, weak session] in
                guard let self, let session, let collections = self.collections else { return false }
                return collections.smartMount == mount && self.navigation.tabGeneration == tab && self.smartCollectionIsVisible(collections) &&
                    collections.smartSearch?.session === session && session.accepts(source) &&
                    self.tasks.commandBuffer === buffer && buffer.matches(submitted)
            }
        }
        else { throw CoreCollectionFailure.invalidInput }
        guard let work else { throw ContentSearchError.staleHit }
        if let command {
            let job = session.operationID
            Task { [weak self, weak session] in
                await work.value
                guard let self, let session, self.collections?.smartSearch?.session === session, session.completedOperation == job else { return }
                self.tasks.commandBuffer.acknowledge(command)
            }
        }
        return .init(success: true, messageKey: session.phase.messageKey)
    }

    func rememberSmartReturn(_ collection: ObjectRef, object: ObjectRef) {
        guard let collections, let presentation = smartPresentation(for: object) else { return }
        collections.smartReturn = .init(id: UUID(), collection: collection, object: object,
            tab: navigation.tabGeneration, presentation: presentation, mount: collections.smartMount)
    }

    func returnToSmartCollection(_ id: UUID?, command: CoreCommandSubmission? = nil) throws {
        guard let collections, let ticket = currentSmartReturn, id == nil || id == ticket.id else {
            throw ContentSearchError.staleHit
        }
        let buffer = tasks.commandBuffer, submitted = command ?? buffer.capture(buffer.text)
        var destination: UUID?
        try collections.open(.reference(ticket.collection), command: command, requiresSmart: true, beforePresent: { [weak self] in
            guard let self, self.collections === collections, self.currentSmartReturn?.id == ticket.id,
                  self.tasks.commandBuffer === buffer, buffer.matches(submitted) else {
                throw ContentSearchError.staleHit
            }
            self.collections?.smartReturn = nil
            self.dismissPreview()
            self.search?.dismissResultsForNavigation()
            self.navigation.selectedTab = .collections
            destination = self.navigation.tabGeneration
        }, stillPresented: { [weak self] in
            guard let self, let destination else { return false }
            return self.collections === collections && collections.smartMount == ticket.mount &&
                self.navigation.tabGeneration == destination && self.tasks.commandBuffer === buffer && buffer.matches(submitted)
        })
    }
}
