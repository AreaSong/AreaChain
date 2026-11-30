import ApplicationCore
import CoreContracts
import Domain
import Foundation

extension CoreWorkspaceSession {
    var currentTrashInspection: CoreTrashInspection? {
        guard let trash, let inspected = trash.inspection, inspected.page == navigation.selectedTab,
              inspected.tabGeneration == navigation.tabGeneration, inspected.queryGeneration == trash.generation,
              inspected.documentPort == tasks.documentPortGeneration, tasks.documentEditingAvailable,
              presentationKey(inspected.subject) == inspected.presentation else { return nil }
        return inspected
    }

    private func presentationKey(_ subject: TrashListItem) -> CoreTrashPresentationKey? {
        let tombstone = subject.tombstone
        switch subject.kind {
        case .task, .record:
            guard let preview, preview.object.owner.object == tombstone.object,
                  subject.kind == .task ? preview.isRecycledTask : preview.isRecycledRecord else { return nil }
            return .document(ObjectIdentifier(preview))
        case .resource:
            guard let resourcePreview, resourcePreview.inspection == tombstone else { return nil }
            return .resource(resourcePreview.id)
        case .bookmark:
            guard !hasPreview, let bookmarks, bookmarks.inspectedTombstone?.reference == tombstone,
                  bookmarks.inspectionTab == navigation.tabGeneration else { return nil }
            return .bookmark(bookmarks.inspectionID)
        case .collection:
            guard !hasPreview, let collections, collections.inspectedTombstone?.reference == tombstone,
                  collections.inspectionTab == navigation.tabGeneration else { return nil }
            return .collection(collections.inspectionID)
        case .tag:
            guard !hasPreview, let tags, tags.current?.reference == tombstone else { return nil }
            return .tag(tags.detailGeneration)
        }
    }

    func revealTrash() {
        search?.dismissResultsForNavigation()
        clearTrashInspection()
        dismissPreview()
        navigation.selectedTab = .trash
    }

    @discardableResult
    func returnToTrash(_ expected: CoreTrashInspection?) -> Bool {
        guard let current = currentTrashInspection,
              expected.map({ $0.id == current.id }) != false else { return false }
        revealTrash()
        reloadTrash()
        return true
    }

    func reloadTrash() {
        guard let trash, navigation.selectedTab == .trash, tasks.documentEditingAvailable else { return }
        if trash.query != nil { trash.refresh() }
        else { trash.load(.init(text: .init(library: library, text: "", localeIdentifier: searchLocaleIdentifier))) }
    }

    private func clearTrashInspection() {
        let prior = trash?.inspection
        trash?.inspection = nil
        if bookmarks?.inspectedTombstone?.reference == prior?.subject.tombstone { bookmarks?.inspectedTombstone = nil }
        if collections?.inspectedTombstone?.reference == prior?.subject.tombstone { collections?.inspectedTombstone = nil }
    }

    @discardableResult
    func invokeTrash(_ operation: CoreTrashOperation, input: CoreTrashInput = .init()) -> Bool {
        guard let action = registry.action(for: operation.identity) as? CoreTrashAction else { return false }
        let result = action.invoke(input)
        tasks.reportFeedback(result)
        return result.success
    }

    func dispatchTrash(_ operation: CoreTrashOperation, item: TrashListItem, ticket: CoreTrashRowTicket?, command: CoreCommandSubmission?) throws
        -> CoreCommandResult {
        guard let trash, item.tombstone.object.library == library else { throw TrashReadError.missingTombstone }
        let document = tasks.documentPortGeneration, nav = navigation.tabGeneration
        let verify = { [weak self] in
            guard let self, self.trash === trash, self.tasks.documentEditingAvailable, self.tasks.documentPortGeneration == document,
                  self.navigation.tabGeneration == nav, ticket.map({ $0.matches(self) }) != false,
                  command.map(self.tasks.commandBuffer.matches) != false else { throw TrashReadError.staleCursor }
        }
        try verify()
        if operation == .inspect {
            let previous = previewIntentID
            let result = try inspectTrash(item, verify: verify, command: command)
            if result.success || (item.kind == .resource && previewIntentID != previous && resourcePreview?.id == previewIntentID) {
                rememberTrashInspection(item)
            }
            return result
        }
        let alreadyWorking = item.kind == .collection && collections?.work != nil || item.kind == .resource && resourceWork != nil
        let result = try restoreTrash(item, verify: verify, command: command)
        if !alreadyWorking { refreshTrashAfterRestore(result, kind: item.kind, trash: trash) }
        return result
    }

    func continueTrashResourceInspection(_ expected: ObjectRevisionRef, fixed: ContentReference?, previewID: UUID?) -> (() -> Void)? {
        guard let source = currentTrashInspection, source.subject.tombstone == expected, case .resource(let id) = source.presentation,
              id == previewID, case .fixed(let version)? = fixed, resourcePreview?.read?.content.reference == version else { return nil }
        return { [weak self] in self?.rememberTrashInspection(source.subject) }
    }

    private func rememberTrashInspection(_ item: TrashListItem) {
        guard let trash, tasks.documentEditingAvailable, let presentation = presentationKey(item) else { return }
        if let current = currentTrashInspection, current.subject == item, current.presentation == presentation { return }
        if item.kind == .resource, previewReturnTab == .trash { previewReturnTab = .attachments }
        trash.inspection = .init(subject: item, presentation: presentation, page: navigation.selectedTab,
            tabGeneration: navigation.tabGeneration, queryGeneration: trash.generation, documentPort: tasks.documentPortGeneration)
    }

    private func inspectTrash(_ item: TrashListItem, verify: @escaping () throws -> Void, command: CoreCommandSubmission?) throws -> CoreCommandResult {
        let expected = item.tombstone, object = expected.object
        switch item.kind {
        case .task:
            let result = taskLifecycle(.inspectRecycled, expected: expected, verify: verify, command: command)
            if result.success, preview?.object.owner.object != object { throw TrashReadError.missingTombstone }
            return result
        case .record:
            let value = try readTrashRecord(expected)
            try verify()
            return try recordAction(.inspectRecycled).invoke(.init(snapshot: value))
                .acknowledging(command, in: tasks.commandBuffer)
        case .resource:
            try verify()
            return try resourceAction(.inspect).invoke(.init(inspection: expected, afterPresentingInspection: { [weak self] in
                self?.rememberTrashInspection(item)
            }), command: command)
        case .bookmark:
            return try bookmarkAction(.inspectRecycled).invoke(
                .init(expectedTombstone: expected, beforeInspection: verify), command: command)
        case .collection:
            return try collectionAction(.inspectRecycled).invoke(
                .init(beforeLifecycleAction: verify, target: .reference(object), expectedRevision: expected.revision), command: command)
        case .tag:
            let value = try readTrashTag(expected)
            try verify()
            return try tagAction(.find).invoke(.init(tag: value, recycled: true), command: command)
        }
    }

    private func restoreTrash(_ item: TrashListItem, verify: @escaping () throws -> Void, command: CoreCommandSubmission?) throws -> CoreCommandResult {
        let expected = item.tombstone, object = expected.object
        switch item.kind {
        case .task: return taskLifecycle(.restore, expected: expected, verify: verify, command: command)
        case .record:
            let value = try readTrashRecord(expected)
            try verify()
            return try recordAction(.restore).invoke(.init(lifecycleCommand: command, snapshot: value))
        case .resource:
            guard let resources else { throw TrashReadError.missingTombstone }
            let value = try resources.readRecycled(.reference(object))
            guard value.metadata.reference == expected else { throw TrashReadError.staleCursor }
            try verify()
            return try resourceAction(.restore).invoke(.init(target: object, lifecycleSnapshot: value), command: command)
        case .bookmark:
            guard let bookmarks else { throw TrashReadError.missingTombstone }
            let value = try bookmarks.current(object)
            guard value.reference == expected, value.isRecycled else { throw TrashReadError.staleCursor }
            try verify()
            return try bookmarkAction(.restore).invoke(.init(snapshot: value, keepsPage: true), command: command)
        case .collection:
            return try collectionAction(.restore).invoke(.init(keepsPage: true, beforeLifecycleAction: verify,
                target: .reference(object), expectedRevision: expected.revision), command: command)
        case .tag:
            let value = try readTrashTag(expected)
            try verify()
            return try tagAction(.restore).invoke(.init(tag: value), command: command)
        }
    }

    private func refreshTrashAfterRestore(_ result: CoreCommandResult, kind: ContentSearchObjectKind, trash: CoreTrashSession) {
        guard navigation.selectedTab == .trash else { return }
        let work: Task<Void, Never>? = switch kind {
        case .collection: result.messageKey == "collections.processing" ? collections?.work : nil
        case .resource: result.messageKey == "resources.processing" ? resourceWork : nil
        default: nil
        }
        guard let work else {
            if result.success { trash.refresh() }
            return
        }
        let generation = trash.generation, tab = navigation.tabGeneration, port = tasks.documentPortGeneration
        Task { [weak self, weak trash] in
            await work.value
            guard let self, let trash, self.trash === trash, tasks.documentEditingAvailable, tasks.documentPortGeneration == port,
                  navigation.selectedTab == .trash, navigation.tabGeneration == tab, trash.generation == generation else { return }
            trash.refresh()
        }
    }

    private func taskLifecycle(_ operation: CoreTaskOperation, expected: ObjectRevisionRef,
                               verify: @escaping () throws -> Void, command: CoreCommandSubmission?) -> CoreCommandResult {
        let origin = command.map { CoreTaskDraftOrigin.command(source: $0.source, submission: $0) }
        let success = tasks.invoke(operation, input: .init(beforeLifecycleAction: verify, expectedDefinition: expected, origin: origin))
        return .init(success: success, messageKey: tasks.messageKey)
    }

    private func readTrashRecord(_ expected: ObjectRevisionRef) throws -> RecordAggregateSnapshot {
        let value = try records.recycling.read(.reference(expected.object))
        guard value.metadata.reference == expected, value.metadata.isRecycled else { throw TrashReadError.staleCursor }
        return value
    }

    private func readTrashTag(_ expected: ObjectRevisionRef) throws -> LibraryTag {
        guard let value = try tags?.port.readTag(.reference(expected.object)),
              value.reference == expected, value.isRecycled else { throw TrashReadError.staleCursor }
        return value
    }

    private func recordAction(_ operation: CoreRecordOperation) throws -> CoreRecordAction {
        guard let action = registry.action(for: .init(operation.rawValue)) as? CoreRecordAction else { throw TrashReadError.missingTombstone }
        return action
    }

    private func resourceAction(_ operation: CoreResourceOperation) throws -> CoreResourceAction {
        guard let action = registry.action(for: .init(operation.rawValue)) as? CoreResourceAction else { throw TrashReadError.missingTombstone }
        return action
    }

    private func bookmarkAction(_ operation: CoreBookmarkOperation) throws -> CoreBookmarkAction {
        guard let action = registry.action(for: .init(operation.id)) as? CoreBookmarkAction else { throw TrashReadError.missingTombstone }
        return action
    }

    private func collectionAction(_ operation: CoreCollectionOperation) throws -> CoreCollectionAction {
        guard let action = registry.action(for: .init(operation.id)) as? CoreCollectionAction else { throw TrashReadError.missingTombstone }
        return action
    }

    private func tagAction(_ operation: CoreTagOperation) throws -> CoreTagAction {
        guard let action = registry.action(for: operation.id) as? CoreTagAction else { throw TrashReadError.missingTombstone }
        return action
    }
}

private extension CoreCommandResult {
    @MainActor func acknowledging(_ command: CoreCommandSubmission?, in buffer: CoreCommandBuffer) -> Self {
        if success, let command { buffer.acknowledge(command) }
        return self
    }
}
