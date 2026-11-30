import ApplicationCore
import CoreContracts
import Foundation

extension CoreWorkspaceSession {
    func filteredResourceSearchSource(_ source: CoreSearchSource?) -> ContentSearchSnapshot? {
        guard let source, let search, search.accepts(source), let snapshot = search.snapshot, snapshot.query.hasFilters else { return nil }
        return snapshot
    }

    func recheckFilteredResource(_ snapshot: ContentSearchSnapshot?, object: ObjectRef) async throws {
        guard let snapshot else { return }
        guard let search else { throw ContentSearchError.staleHit }
        try await search.recheckFilteredHit(snapshot, object: object)
    }

    func awaitFilteredResourcePresentation(_ hit: ContentSearchHit) async throws {
        guard hit.kind == .resource else { return }
        let generation = previewIntentID
        await resourcePreviewWork?.value
        guard resourcePreview?.id == generation, resourcePreview?.read?.snapshot.metadata.reference == hit.object else {
            if tasks.messageKey == "content.search.unavailableTag" { throw ContentSearchError.unavailableTag }
            throw ContentSearchError.staleHit
        }
    }

    func acceptsResourceSearch(_ source: CoreSearchSource?, filtered: Bool, on tab: UUID) -> Bool {
        guard let source else { return true }
        if search?.source == source, !filtered || navigation.tabGeneration == tab { return true }
        if !filtered { dismissPreview() }
        resourcePreviewWork = nil
        return false
    }

    func closeImageEditorForResourcePreview(viewingOnly: Bool) {
        if !viewingOnly { imageEdits?.closeEditor() }
    }

    func finishDeferredResourcePreview(_ value: CoreResourcePresentation, searchSource: CoreSearchSource?, viewingOnly: Bool) {
        if searchSource != nil { closeImageEditorForResourcePreview(viewingOnly: viewingOnly) }
        presentResourcePreview(value, fromSearch: searchSource != nil)
    }

    func cancelImageViewing() {
        imageNavigationWork?.cancel(); imageNavigationWork = nil; imageViewer.close()
    }
    func completeImageViewCommand(_ command: CoreCommandSubmission) {
        if let query = previewSearchQuery, tasks.commandBuffer.matches(command) { restoreSearchInput(query.text) }
        else { tasks.commandBuffer.acknowledge(command) }
    }
    func makeImageGallery(searchSource: CoreSearchSource?) -> CoreResourceImageGallery {
        if searchSource != nil, let search, let snapshot = search.snapshot {
            return .init(library: library, references: search.items.compactMap(\.resourceVersion),
                origin: .search(snapshot: snapshot, next: search.next, pageSize: search.pageSize))
        }
        return .init(library: library, references: [], origin: .single)
    }
    func resourceListImageGallery() -> CoreResourceImageGallery {
        if let resources {
            return .init(library: library,
                references: resources.items.filter { $0.content.mediaType.hasPrefix("image/") }.map(\.content.reference),
                origin: .resources(generation: resources.listGeneration, next: resources.next))
        }
        return .init(library: library, references: [], origin: .single)
    }
    @discardableResult func invokeImageView(_ operation: CoreResourceImageViewOperation,
                                           input: CoreResourceImageViewInput = .init()) -> Bool {
        guard let action = registry.action(for: .init(operation.actionID)) as? CoreResourceImageViewAction else { return false }
        let result = action.invoke(input); tasks.reportFeedback(result.messageKey); return result.success
    }
    func navigateImage(direction: Int, command: CoreCommandSubmission?) -> CoreCommandResult {
        guard imageNavigationWork == nil, let resources, let presentation = resourcePreview,
              let selected = imageViewer.source, var gallery = imageViewer.gallery,
              gallery.library == library, let index = gallery.references.firstIndex(of: selected),
              direction == -1 || direction == 1 else { return .init(success: false, messageKey: "image.viewer.stale") }
        let generation = imageViewer.generation, previewID = presentation.id
        imageNavigationWork = Task { [weak self] in
            do {
                guard let self else { return }
                guard let current = presentation.read else { throw CoreResourceFailure.invalidInput }
                try resources.requireActive(.init(current.snapshot.metadata))
                var position = index + direction
                while true {
                    try Task.checkCancellation(); try self.validateImageGallery(gallery)
                    if position < 0 { throw CoreImageGalleryBoundary.end }
                    if position >= gallery.references.count {
                        guard direction > 0, gallery.hasMore else { throw CoreImageGalleryBoundary.end }
                        try await self.extendImageGallery(&gallery)
                        continue
                    }
                    let target = gallery.references[position]
                    if case .search(let snapshot, _, _) = gallery.origin, let search = self.search {
                        try await search.recheckFilteredHit(snapshot, object: target.object)
                    }
                    let input = try await resources.openImageVersion(target)
                    guard self.imageViewer.generation == generation, self.resourcePreview?.id == previewID else { return }
                    try self.validateImageGallery(gallery)
                    try resources.requireActive(.init(current.snapshot.metadata))
                    if !input.content.mediaType.hasPrefix("image/") { position += direction; continue }
                    self.imageNavigationWork = nil
                    self.startResourcePreview(.fixed(target), command: command, searchSource: self.resourcePreviewSearchSource,
                        imageGallery: gallery, viewingOnly: true)
                    return
                }
            } catch {
                guard let self, self.imageViewer.generation == generation, self.resourcePreview?.id == previewID else { return }
                self.imageNavigationWork = nil
                let key = error is CoreImageGalleryBoundary ? "image.viewer.boundary" : "image.viewer.galleryUnavailable"
                self.imageViewer.reportFailure(key); self.tasks.reportFeedback(key)
            }
        }
        return .init(success: false, messageKey: "image.viewer.loading")
    }
    func validateImageGallery(_ gallery: CoreResourceImageGallery) throws {
        guard gallery.library == library else { throw CoreResourceFailure.invalidInput }
        switch gallery.origin {
        case .single: break
        case .resources(let generation, _):
            guard resources?.listGeneration == generation else { throw CoreResourceFailure.invalidInput }
        case .search(let snapshot, _, _):
            guard search?.snapshot?.id == snapshot.id, search?.query == snapshot.query else { throw CoreResourceFailure.invalidInput }
        }
    }
    private func extendImageGallery(_ gallery: inout CoreResourceImageGallery) async throws {
        switch gallery.origin {
        case .resources(let generation, let cursor):
            guard let cursor, let resources else { throw CoreResourceFailure.invalidInput }
            let page = try await resources.imageGalleryPage(after: cursor, generation: generation)
            guard page.next != cursor else { throw CoreResourceFailure.invalidInput }
            try gallery.append(page.items.filter { $0.content.mediaType.hasPrefix("image/") }.map(\.content.reference))
            gallery.origin = .resources(generation: generation, next: page.next)
        case .search(let snapshot, let cursor, let size):
            guard let cursor, let search else { throw CoreResourceFailure.invalidInput }
            let page = try await search.page(snapshot, after: cursor, limit: size)
            guard page.next != cursor else { throw CoreResourceFailure.invalidInput }
            try gallery.append(page.items.compactMap(\.resourceVersion))
            gallery.origin = .search(snapshot: snapshot, next: page.next, pageSize: size)
        case .single: throw CoreResourceFailure.invalidInput
        }
    }
}

private enum CoreImageGalleryBoundary: Error { case end }
