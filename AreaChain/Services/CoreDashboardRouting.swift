import ApplicationCore
import CoreContracts
import Domain
import Foundation

@MainActor
struct CoreDashboardResourceOpening {
    let revision: ObjectRevisionRef
    let verify: () throws -> Void
    let didPresent: () -> Void

    func validate(_ presented: ObjectRevisionRef) throws {
        guard presented == revision else { throw DashboardReadError.stale }
        try verify()
    }

    func acceptsFailure(_ error: Error, workspace: CoreWorkspaceSession) -> Bool {
        do {
            try verify()
            if error as? DashboardReadError == .stale { throw DashboardReadError.stale }
            return true
        } catch DashboardReadError.stale {
            workspace.dashboard.report(DashboardReadError.stale)
            return false
        } catch { return false }
    }
}

extension CoreWorkspaceSession {
    var dashboardAvailable: Bool { dashboard.port != nil && tasks.definitions.isAvailable }
    var dashboardIsVisible: Bool {
        tasks.documentEditingAvailable && dashboardAvailable && showsPlanLocation(.tab(.dashboard)) &&
            navigation.selectedTagID == nil && !navigation.isShowingShellPreview
    }
    var dashboardSource: CoreDashboardSource {
        .init(generation: dashboard.generation, tab: navigation.tabGeneration,
            taskPort: tasks.documentPortGeneration, recordPort: records.documentPortGeneration, tagPort: tags?.portGeneration)
    }

    func supportsDashboard(_ metric: DashboardMetric) -> Bool {
        switch metric {
        case .recent(let kind): dashboardContentKinds.contains(kind)
        case .distribution(.tag), .distribution(.activeTags), .distribution(.matchingTags):
            tags != nil && registry.action(for: CoreTagOperation.find.id) is CoreTagAction
        default: true
        }
    }

    var dashboardContentKinds: [DashboardContentKind] {
        DashboardContentKind.allCases.filter { kind in
            switch kind {
            case .record: true
            case .resource: resources != nil
            case .bookmark: bookmarks != nil
            }
        }
    }

    func installDashboard(_ port: (any DashboardReadingPort)?) {
        dashboard.replace(port)
        navigation.pageHelp.invalidate()
        let operations = CoreDashboardOperation.allCases
        if dashboardAvailable { registry.register(StandardActionCatalog.coreDashboardActions(workspace: self)) }
        else { operations.forEach { registry.unregister($0.id) } }
    }

    func dashboardQuery() throws -> DashboardQuery {
        try .init(library: library, zone: dashboardDisplayZone(), observedAt: .init(tasks.today.clock()))
    }

    func dashboardMatches(_ query: DashboardQuery) -> Bool {
        guard let zone = try? dashboardDisplayZone(), query.zone == zone,
              let now = try? Instant(tasks.today.clock()), now >= query.observedAt,
              let day = try? DashboardQuery.day(at: now, in: zone) else { return false }
        return day == query.today && query.library == library
    }

    func dashboardClockDelay() throws -> TimeInterval {
        let zone = try dashboardDisplayZone()
        let now = tasks.today.clock()
        var calendar = Calendar(identifier: .gregorian)
        guard let resolved = TimeZone(identifier: zone.identifier) else { throw DomainValidation.invalidTimeZone }
        calendar.timeZone = resolved
        guard let next = calendar.dateInterval(of: .day, for: now)?.end, next > now else { throw DomainValidation.invalidDate }
        return next.timeIntervalSince(now)
    }

    private func dashboardDisplayZone() throws -> PlanningTimeZone {
        try dashboard.zone ?? PlanningTimeZone(tasks.today.displayZone().identifier)
    }

    func dashboardSourceChanged() {
        guard dashboardAvailable else { return }
        dashboard.invalidate()
        dashboard.observe(self, force: false)
    }

    @discardableResult func invokeDashboard(_ operation: CoreDashboardOperation, input: CoreDashboardInput = .init()) -> Bool {
        guard let action = registry.action(for: operation.id) as? CoreDashboardAction else { return false }
        let result = action.invoke(input)
        tasks.reportFeedback(result)
        return result.success
    }

    func performDashboard(_ operation: CoreDashboardOperation, input: CoreDashboardInput,
                          command: CoreCommandSubmission?) throws -> Bool {
        switch operation {
        case .show:
            let zone: PlanningTimeZone?
            if let value = input.zone { zone = value == "system" ? nil : try PlanningTimeZone(value) }
            else { zone = dashboard.zone }
            if !dashboardIsVisible {
                if retirePagePresentationForNavigation() != nil { throw CoreTaskFailure.invalidInput }
                navigation.revealTab(.dashboard)
            }
            dashboard.returnedFrom = nil
            dashboard.selectZone(zone)
            dashboard.overview()
            dashboard.observe(self, force: true)
        case .refresh:
            guard dashboardIsVisible else { throw CoreTaskFailure.invalidInput }
            dashboard.observe(self, force: true)
        case .drill:
            guard dashboardIsVisible, let metric = input.metric else { throw CoreTaskFailure.invalidInput }
            guard supportsDashboard(metric) else { throw LibraryTagError.unavailable }
            try dashboard.choose(metric, workspace: self, command: command)
            return true
        case .more:
            guard dashboardIsVisible else { throw CoreTaskFailure.invalidInput }
            try dashboard.more(workspace: self, command: command)
            return true
        case .open:
            guard dashboardIsVisible, let row = input.row else { throw CoreTaskFailure.invalidInput }
            if try openDashboardRow(row, command: command) { return true }
        case .back:
            try backToDashboard(input.returnID)
        }
        if let command { tasks.commandBuffer.acknowledge(command) }
        return dashboard.isReading
    }

    func dashboardTarget(_ word: CommandWord) throws -> DashboardRow {
        let visible = try dashboardRows()
        let matches: [DashboardRow]
        switch try CommandTargetResolver.classify(word, in: .init(library: library)) {
        case .lookup(.occurrence(let ref)): matches = visible.filter { $0.identity == .execution(ref) }
        case .lookup(.definition(let ref)): matches = visible.filter { $0.identity == .object(ref) }
        case .lookup(.name(let name)): matches = visible.filter { $0.title?.utf8.elementsEqual(name.utf8) == true }
        default: throw CoreTaskFailure.invalidInput
        }
        guard matches.count == 1, let row = matches.first else { throw CoreTaskFailure.invalidInput }
        return row
    }

    private func dashboardRows() throws -> [DashboardRow] {
        _ = try dashboard.requireAnchor(in: self)
        if dashboard.drill != nil { return dashboard.rows }
        return dashboard.snapshot?.recent.filter { dashboardContentKinds.contains($0.kind) }.map(DashboardRow.recent) ?? []
    }

    private func openDashboardRow(_ row: DashboardRow, command: CoreCommandSubmission?) throws -> Bool {
        let anchor = try dashboard.requireAnchor(in: self)
        guard let reader = dashboard.port, try dashboardRows().contains(row) else { throw DashboardReadError.stale }
        let origin = dashboardSource
        let submission = command ?? tasks.commandBuffer.capture(tasks.commandBuffer.text)
        let verify = { [weak self] in
            guard let self, self.dashboardSource == origin, self.dashboardIsVisible,
                  self.dashboardMatches(anchor.query), self.tasks.commandBuffer.matches(submission) else {
                throw CoreCalendarPresentationError.staleSource
            }
            try reader.checkDashboard(anchor, cancellation: .init())
        }
        switch row {
        case .execution(let item):
            let draft = try openPlanExecution(item, command: command, assertCurrent: verify, select: {})
            rememberDashboardDetail(.task(editor: tasks.editorSelectionGeneration, draft: draft.id))
        case .recent(let entry):
            return try openDashboardContent(entry, verify: verify, command: command)
        case .definition(let candidate):
            try openDashboardDefinition(candidate, verify: verify)
        case .tag(let tag):
            try openDashboardTag(tag, verify: verify)
        }
        return false
    }

    private func openDashboardDefinition(_ candidate: TaskDefinitionPage.Candidate, verify: @escaping () throws -> Void) throws {
        let observed = candidate.definition, object = observed.reference.object
        let content = try tasks.definitions.read(.definition(object), library: library)
        guard content.definition == observed, content.document.version == candidate.content else { throw DashboardReadError.stale }
        try tasks.openTaskEditor(.init(beforeLifecycleAction: verify, expectedDefinition: observed.reference, definitionContent: content))
        guard let draft = tasks.activeSharedDraft, draft.object == object else { throw CoreTaskFailure.invalidInput }
        rememberDashboardDetail(.task(editor: tasks.editorSelectionGeneration, draft: draft.id))
    }

    private func openDashboardTag(_ tag: LibraryTag, verify: @escaping () throws -> Void) throws {
        guard supportsDashboard(.distribution(.activeTags)), let tags,
              let action = registry.action(for: CoreTagOperation.find.id) as? CoreTagAction else { throw LibraryTagError.unavailable }
        try verify()
        let result = action.invoke(.init(tag: tag, mount: tags.portGeneration, beforePresent: verify))
        guard result.success, tags.current == tag else { throw DashboardReadError.stale }
        rememberDashboardDetail(.tag(tag.reference.object, selection: tags.selectionIntent))
    }

    private func openDashboardContent(_ entry: DashboardRecentContent, verify: @escaping () throws -> Void,
                                      command: CoreCommandSubmission?) throws -> Bool {
        let object = entry.revision.object
        switch entry.kind {
        case .record:
            guard !records.pendingReferences.contains(object) else { throw CoreTaskFailure.invalidInput }
            let value = try records.readTarget(.reference(object))
            guard value.metadata.reference == entry.revision else { throw DashboardReadError.stale }
            try verify()
            guard let action = registry.action(for: .init(CoreRecordOperation.open.rawValue)) as? CoreRecordAction,
                  action.invoke(.init(target: object, snapshot: value)).success,
                  let draft = records.activeDraft else { throw CoreTaskFailure.reportedFailure }
            rememberDashboardDetail(.record(editor: records.editorSelectionGeneration, draft: draft.document.id))
        case .resource:
            guard resources != nil else { throw CoreTaskFailure.invalidInput }
            try verify()
            startResourcePreview(.current(object), command: command, viewingOnly: true, dashboardOpen: .init(revision: entry.revision,
                verify: verify, didPresent: { [weak self] in
                    if let self, let id = self.resourcePreview?.id {
                        self.rememberDashboardDetail(.resource(object, presentation: id))
                    }
                }))
            return true
        case .bookmark:
            let value = try currentBookmark(object)
            guard value.reference == entry.revision else { throw DashboardReadError.stale }
            try verify()
            try presentBookmark(value, for: .current(object), position: .object, command: command)
            guard let bookmarks else { throw CoreTaskFailure.invalidInput }
            rememberDashboardDetail(.bookmark(object, editor: bookmarks.editorGeneration))
        }
        return false
    }

    private func rememberDashboardDetail(_ detail: CoreDashboardReturn.Detail) {
        dashboard.returnedFrom = .init(detail: detail, tab: navigation.tabGeneration, taskPort: tasks.documentPortGeneration,
            recordPort: records.documentPortGeneration, tagPort: tags?.portGeneration)
    }

    var currentDashboardReturn: CoreDashboardReturn? {
        guard let ticket = dashboard.returnedFrom, tasks.documentEditingAvailable, search?.isPresented != true,
              ticket.tab == navigation.tabGeneration, ticket.taskPort == tasks.documentPortGeneration,
              ticket.recordPort == records.documentPortGeneration, ticket.tagPort == tags?.portGeneration else { return nil }
        let matches: Bool
        switch ticket.detail {
        case .task(let editor, let draft):
            matches = activePlanEditorMatches(port: ticket.taskPort, tab: ticket.tab, editor: editor, draft: draft)
        case .record(let editor, let draft):
            matches = navigation.selectedTab == .diary && !hasPreview &&
                records.editorSelectionGeneration == editor && records.activeDraft?.document.id == draft
        case .resource(let object, let presentation):
            matches = navigation.selectedTab == .attachments && resourcePreview?.reference.object == object &&
                resourcePreview?.id == presentation
        case .bookmark(let object, let editor):
            matches = navigation.selectedTab == .bookmarks && !hasPreview && bookmarks?.editing == object &&
                bookmarks?.editorGeneration == editor
        case .tag(let object, let selection):
            matches = navigation.selectedTab == .tags && !hasPreview && tags?.current?.reference.object == object &&
                tags?.selectionIntent == selection && tags?.memberResult == nil && tags?.current?.isRecycled == false
        }
        return matches ? ticket : nil
    }

    private func backToDashboard(_ id: UUID?) throws {
        if let ticket = currentDashboardReturn, id == nil || ticket.id == id {
            if retirePagePresentationForNavigation() != nil { throw CoreTaskFailure.invalidInput }
            dashboard.returnedFrom = nil
            navigation.revealTab(.dashboard)
            dashboard.observe(self, force: true)
        } else if id == nil, dashboardIsVisible, dashboard.drill != nil {
            dashboard.overview()
        } else { throw CoreTaskFailure.invalidInput }
    }
}
