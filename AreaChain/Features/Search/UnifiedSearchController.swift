import Foundation
import Observation

/// 输入缓冲与只读结果的组合。业务查询仍属于协调者，选择/展开仍属于 ReadSession。
@Observable @MainActor
final class UnifiedSearchController {
    private(set) var buffer: UnifiedSearchBuffer
    var navigationRouter: WorkspaceSearchRouter?
    var returnSearch: UnifiedSearchReturnContext?
    @ObservationIgnored var commandReturnPending = false
    var navigationQueryRevision: UInt64 = 0
    @ObservationIgnored var captureSearchScroll: (() -> CGPoint?)?
    var restoreSearchScroll: (version: UUID, point: CGPoint)?
    var preservedSearchScrollVersion: UUID?
    var navigationMessage = ""
    var helpCardPresented = false
    var contentOwnerMessage = "unified.content.ownerHint"
    @ObservationIgnored var navigationTask: Task<Void, Never>?
    var navigationRequestID: UUID?
    var inputFocused = true
    @ObservationIgnored var trustedPage: (() throws -> ContentQueryPageContext)?
    @ObservationIgnored var contentCommandTask: Task<Void, Never>?
    @ObservationIgnored var resumeTask: Task<Void, Never>?
    var objectSelectionLocation: String?
    var messageKey = "unified.results.awaiting"
    private(set) var revision: UInt64 = 0
    private(set) var controlFocus: ContentQueryDisplayControl?
    private(set) var focusRevision: UInt64 = 0
    let session: ContentQueryReadSession
    let inputReset = UnifiedSearchInputReset()
    @ObservationIgnored let coordinator: CommandHandoffCoordinator

    @ObservationIgnored private let read: () async throws -> ContentQueryReadEffect
    @ObservationIgnored private let recordOpen: (ContentQueryBrowseOpen) -> Void
    @ObservationIgnored private var observer: UUID?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored var focusResults: ((ContentQueryBrowseFocus) -> Void)?

    init(session: ContentQueryReadSession, coordinator: CommandHandoffCoordinator,
         buffer: UnifiedSearchBuffer, read: @escaping () async throws -> ContentQueryReadEffect,
         recordOpen: @escaping (ContentQueryBrowseOpen) -> Void) {
        self.session = session
        self.coordinator = coordinator
        self.buffer = buffer
        self.read = read
        self.recordOpen = recordOpen
        observer = session.displayUpdates.observe { [weak self] change in self?.changed(change) }
    }

    var actions: UnifiedSearchActions {
        .init(edit: edit, accept: accept, focus: { [weak self] in self?.inputFocused = $0 },
              intent: { [weak self] in self?.intent($0, source: $1) })
    }

    var operationVisible: Bool {
        !session.isMasked
            && (try? session.validateDisplayHost(expecting: buffer.lease)) != nil
            && !isNavigationPresented
    }

    var queryInputText: String {
        guard let query = try? coordinator.host(buffer.lease.ownership.hostID).session.query,
              case .content(let content) = query.input else { return "" }
        return content.source
    }

    var isCommandInput: Bool {
        cliSession.shouldIntercept(text: buffer.text)
    }

    var hasUnsavedCommandWork: Bool { false }

    var hidesResultsForCommand: Bool {
        isCommandInput
    }

    var showsNavigationMessage: Bool {
        !navigationMessage.isEmpty && navigationMessage != "unified.navigation.hint"
    }

    var showsNavigationFeedback: Bool {
        showsNavigationMessage
    }

    func validates(_ source: UnifiedSearchBuffer) -> Bool {
        source.lease == buffer.lease
            && source.version == buffer.version
            && source.privacyRevision == buffer.privacyRevision
            && (try? coordinator.validate(buffer.lease)) != nil
    }

    func validatesExactInput(_ source: UnifiedSearchBuffer?) -> Bool {
        guard let source else { return false }
        return validates(source) && buffer.text.utf8.elementsEqual(source.text.utf8)
    }

    func validatesWindowCloseInput(_ source: UnifiedSearchBuffer?, afterClose: Bool = false) -> Bool {
        guard let source, source.inputRevision == buffer.inputRevision, source.lease == buffer.lease,
              source.privacyRevision == buffer.privacyRevision, source.selectingObjects == buffer.selectingObjects,
              buffer.text.utf8.elementsEqual(source.text.utf8), (try? coordinator.validate(buffer.lease)) != nil else { return false }
        return source.version == buffer.version || (afterClose && session.isMasked)
    }

    func accept(_ request: UnifiedSearchEdit) -> UnifiedSearchBuffer? {
        edit(request)
    }

    func edit(_ request: UnifiedSearchEdit) -> UnifiedSearchBuffer? {
        guard validates(request.source) else { return nil }
        cliSession.updateForInput(request.text)
        if request.text != buffer.text { navigationMessage = "" }
        let content = !cliSession.shouldIntercept(text: request.text)
        guard let request = resumedRequest(request, reread: !content) else { return nil }
        if content {
            newNavigationQuery()
            do {
                try session.modelDidChange(expecting: buffer.lease.ownership)
                try coordinator.send(.query(.setInput(request.text)), expecting: request.source.lease)
            } catch { reportGate(); return nil }
        } else {
            navigationRouter?.navigation.searchPresentation = true
        }
        guard let owned = try? coordinator.host(buffer.lease.ownership.hostID) else { return nil }
        buffer = .init(lease: owned.lease, version: buffer.version + 1, text: request.text,
                       privacyRevision: buffer.privacyRevision, inputRevision: buffer.inputRevision &+ 1)
        if content {
            navigationRouter?.navigation.searchPresentation = owned.session.query.showsResults
                || cliSession.shouldPresentPanel(for: request.text)
            refresh()
        }
        return buffer
    }

    func prefillExample(_ text: String) {
        helpCardPresented = false
        cliSession.updateForInput(text)
        _ = publishOperation(text: text)
        navigationRouter?.navigation.searchPresentation = true
        requestInputFocus()
    }

    /// 显式重读与“加载更多”分离；异步完成不能覆盖之后的输入或新所有权。
    func refresh() {
        task?.cancel()
        let source = buffer
        task = Task { @MainActor [weak self] in
            guard let self, self.validates(source), !self.isCommandInput else { return }
            do {
                let effect = try await self.readObjectSource()
                guard self.validates(source), !Task.isCancelled else { return }
                self.applyFocus(effect.pagination?.browse.focus)
            } catch {
                guard self.validates(source), !Task.isCancelled else { return }
                self.messageKey = self.session.isMasked ? "unified.results.masked" : "unified.results.readFailed"
                if let gate = error as? ContentQueryReadSessionError, Self.explainedGates.contains(gate) { self.reportGate(gate) }
                self.revision &+= 1
            }
        }
    }

    func intent(_ intent: UnifiedSearchIntent, source: UnifiedSearchBuffer) {
        guard validates(source) else { return }
        if session.isMasked || (trustedPage != nil && queryAwaitsTrustedPage), intent != .escape {
            resumeForExplicitAction(source: source) { [weak self] renewed in self?.intent(intent, source: renewed) }
            return
        }
        if handleCLIIntentIfApplicable(intent, source: source) { return }
        if hidesResultsForCommand, case .results = intent { return }
        guard let publication = try? session.presentation() else { return }
        let version = publication.pagination.snapshot.version
        switch intent {
        case .results(let direction):
            browse(.init(version: version, action: .move(direction > 0 ? .next : .previous, inputEditing: false)), source: source)
        case .open:
            guard !isCommandInput else { return }
            browse(.init(version: version, action: .open(inputEditing: false)), source: source)
        case .escape:
            browse(.init(version: version, action: .focusInput), source: source)
        case .submit, .selectActive: break
        }
    }

    func browse(_ event: ContentQueryBrowseEvent, source: UnifiedSearchBuffer) {
        guard validates(source), let effect = try? session.browse(event), effect.rejection == nil else { return }
        applyFocus(effect.focus)
        if case .open = event.action, let open = try? session.consumeOpenIntent() {
            if navigationRouter != nil { openResult(open, source: source) }
            else { recordOpen(open); navigationMessage = "unified.navigation.unassembled" }
        }
    }

    func load(_ event: ContentQueryPaginationEvent, source: UnifiedSearchBuffer) {
        guard validates(source), let effect = try? session.loadMore(event), effect.didPublish else { return }
        applyFocus(effect.browse.focus)
    }

    func detach() {
        invalidateNavigation(privacy: true)
        contentCommandTask?.cancel(); contentCommandTask = nil
        resumeTask?.cancel(); resumeTask = nil
        task?.cancel()
        if let observer { session.displayUpdates.remove(observer) }
        observer = nil; focusResults = nil; captureSearchScroll = nil; restoreSearchScroll = nil
        UnifiedSearchCLISession.removeSession(for: self)
        session.detach()
    }

    @discardableResult
    func publishOperation(text: String) -> UnifiedSearchBuffer? {
        guard let owned = try? coordinator.host(buffer.lease.ownership.hostID),
              owned.lease.ownership == buffer.lease.ownership else { return nil }
        buffer = .init(lease: owned.lease, version: buffer.version + 1, text: text,
            privacyRevision: buffer.privacyRevision, inputRevision: buffer.inputRevision &+ 1)
        if text.isEmpty, !cliSession.shouldPresentPanel(for: "") {
            navigationRouter?.navigation.searchPresentation = owned.session.query.showsResults
        } else if cliSession.shouldPresentPanel(for: text) {
            navigationRouter?.navigation.searchPresentation = true
        }
        revision &+= 1
        return buffer
    }

    func replaceOperationInputText(_ text: String) {
        buffer = .init(lease: buffer.lease, version: buffer.version, text: text,
            privacyRevision: buffer.privacyRevision, inputRevision: buffer.inputRevision &+ 1)
    }

    func refreshOperationPresentation() { revision &+= 1 }

    func readObjectSource() async throws -> ContentQueryReadEffect {
        let contents = navigationRouter?.contents
        let source = try contents?.captureSource()
        let effect = try await read()
        if let source { try contents?.bindSource(source, publication: session.presentation()) }
        return effect
    }

    func setObjectInputMode(_ selecting: Bool) {
        guard buffer.selectingObjects != selecting else { return }
        buffer = .init(lease: buffer.lease, version: buffer.version + 1, text: buffer.text,
            privacyRevision: buffer.privacyRevision, selectingObjects: selecting, inputRevision: buffer.inputRevision &+ 1)
        revision &+= 1
    }

    func renewObjectCandidateSource() {
        buffer = .init(lease: buffer.lease, version: buffer.version + 1, text: buffer.text,
            privacyRevision: buffer.privacyRevision, selectingObjects: true, inputRevision: buffer.inputRevision &+ 1)
        revision &+= 1
    }

    private func applyFocus(_ focus: ContentQueryBrowseFocus?) {
        guard let focus else { return }
        if focus == .input { session.displayUpdates.focusedControl = nil; inputFocused = true }
        else {
            inputFocused = false
            focusResults?(focus)
            if case .control(let control) = focus {
                controlFocus = control
                focusRevision &+= 1
            }
        }
    }

    private func changed(_ change: ContentQueryDisplayUpdates.Change) {
        revision &+= 1
        if change != .published, navigationRouter?.contents?.content != nil || navigationRouter?.contents?.loading == true {
            navigationRouter?.contents?.invalidate()
            navigationMessage = "unified.content.stale"
        }
        if change != .published, navigationRouter?.navigation.navigationObject != nil {
            invalidateNavigation(privacy: change == .privacyInvalidated)
        }
        if change == .privacyInvalidated {
            invalidateNavigation(privacy: true)
            task?.cancel()
            let current = try? coordinator.host(buffer.lease.ownership.hostID).lease
            let lease = current?.ownership == buffer.lease.ownership ? current! : buffer.lease
            buffer = .init(lease: lease, version: buffer.version + 1, text: "",
                           privacyRevision: buffer.privacyRevision + 1, inputRevision: buffer.inputRevision &+ 1)
            inputReset.invalidate(buffer)
            messageKey = "unified.results.invalidated"
        } else if change == .invalidated {
            if session.isMasked {
                buffer = .init(lease: buffer.lease, version: buffer.version + 1, text: buffer.text,
                    privacyRevision: buffer.privacyRevision, inputRevision: buffer.inputRevision)
            }
            messageKey = session.isMasked ? "unified.results.masked" : "unified.results.awaiting"
        }
    }

    func renewBuffer(_ lease: CommandHostLease) {
        buffer = .init(lease: lease, version: buffer.version + 1, text: buffer.text,
                       privacyRevision: buffer.privacyRevision, selectingObjects: buffer.selectingObjects, inputRevision: buffer.inputRevision &+ 1)
    }
}
