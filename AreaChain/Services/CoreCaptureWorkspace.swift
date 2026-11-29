import AppKit
import ApplicationCore
import CoreContracts
import Foundation
import Observation

/// 捕获后的保存只交共享journal；恢复列表不依赖当前进程的像素缓存。
@MainActor @Observable final class CoreCaptureWorkspace {
    let session: CoreCaptureSession
    let bridge: CoreCapturedResourceBridge
    let targets: [CoreCaptureTarget]
    private(set) var platformSnapshot: CoreSCKCaptureDirectorySnapshot?
    @ObservationIgnored private let platformDirectory: CoreSCKCaptureDirectory?
    private let basePolicy: CoreCapturePolicy
    @ObservationIgnored private var controlWindows: [UUID: CoreCaptureControlReference] = [:]
    @ObservationIgnored private var declaredControlHosts: Set<UUID> = []
    var controlPolicyReady: Bool {
        return declaredControlHosts.allSatisfy { controlWindows[$0]?.window != nil }
    }
    var policy: CoreCapturePolicy {
        var ids = basePolicy.controlWindowIDs
        let registered = controlWindows.values.compactMap { reference -> UInt32? in
            guard let window = reference.window, window.isVisible, let id = UInt32(exactly: window.windowNumber), id > 0 else { return nil }; return id
        }.sorted()
        for id in registered where !ids.contains(id) { ids.append(id) }
        return .init(controlWindowIDs: ids)
    }
    var name = ""
    var notes = ""
    private(set) var listGeneration = UUID()
    private(set) var isRetired = false
    private(set) var next: CommitRequestRef?
    private(set) var journals: [CapturedImportSnapshot] = []
    private(set) var messageKey = "capture.ready" { didSet { onFeedback?(messageKey) } }
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    @ObservationIgnored var onFeedback: ((String) -> Void)?
    @ObservationIgnored var onPublished: ((ResourceSnapshot, UUID?) -> Void)?
    @ObservationIgnored private var prepared: [UUID: [CapturedImportSnapshot]] = [:]
    @ObservationIgnored private var installed: Set<UUID> = []
    @ObservationIgnored private let ownWindowSource: (@MainActor (CoreCaptureCancellation) async throws -> CoreCaptureLaunch)?
    @ObservationIgnored private var ownCancellation: CoreCaptureCancellation?
    private(set) var lastDiagnostic: CoreSCKCaptureDiagnostic?
    private(set) var ownCleanup: CoreCaptureCleanup?
    private var ownAwaitingTarget = false
    private var ownIntent: UUID?
    private var preparing: Set<UUID> = []
    var isBusy: Bool { work != nil || session.work != nil }
    var hasUnsettledWindowInput: Bool {
        isBusy || !preparing.isEmpty || !name.isEmpty || !notes.isEmpty || session.captures.keys.contains { prepared[$0] == nil }
    }
    var hasSyntheticSource: Bool { !isRetired && session.hasSource }
    var hasPlatformDirectory: Bool { !isRetired && platformDirectory != nil }
    var hasOwnWindowSource: Bool { !isRetired && ownWindowSource != nil }
    var canSample: Bool { hasSyntheticSource || hasPlatformDirectory || hasOwnWindowSource }
    var canCancel: Bool { !isRetired && (ownAwaitingTarget || session.state == .capturing) }
    var cancelIdentity: UUID? { ownIntent ?? session.active }
    init(session: CoreCaptureSession, bridge: CoreCapturedResourceBridge, targets: [CoreCaptureTarget], policy: CoreCapturePolicy,
         ownWindowSource: (@MainActor (CoreCaptureCancellation) async throws -> CoreCaptureLaunch)? = nil,
         platformDirectory: CoreSCKCaptureDirectory? = nil) {
        self.session = session; self.bridge = bridge; self.targets = targets; self.basePolicy = policy
        self.ownWindowSource = ownWindowSource; self.platformDirectory = platformDirectory
    }
    func retire() {
        isRetired = true
        onFeedback = nil; onPublished = nil
        session.retire(); bridge.retire()
        prepared = [:]; preparing = []; installed = []; journals = []; next = nil
        name = ""; notes = ""
        ownCancellation?.cancel(); ownIntent = nil
        controlWindows = [:]; declaredControlHosts = []; platformSnapshot = nil
    }

    private func requireActive() throws {
        guard !isRetired else { throw CoreCaptureError.unavailable }
    }
    func beginControlHost(_ identity: UUID) {
        guard !isRetired else { return }
        declaredControlHosts.insert(identity)
    }
    func resolveControlHost(_ identity: UUID, window: NSWindow?) {
        guard !isRetired, declaredControlHosts.contains(identity) else { return }
        if let window { controlWindows[identity] = CoreCaptureControlReference(window) }
        else { controlWindows.removeValue(forKey: identity) }
    }
    func endControlHost(_ identity: UUID) {
        declaredControlHosts.remove(identity); controlWindows.removeValue(forKey: identity)
    }
    func capture(_ target: CoreCaptureTarget, command: CoreCommandSubmission? = nil, buffer: CoreCommandBuffer? = nil) throws {
        try capture(.init(target: target, origin: .synthetic), command: command, buffer: buffer)
    }
    func targets(for origin: CoreCaptureOrigin) -> [CoreCaptureTarget] {
        guard origin == .platform else { return targets }
        return (platformSnapshot?.surfaces.map(CoreCaptureTarget.display) ?? []) + (platformSnapshot?.windows.map(CoreCaptureTarget.window) ?? [])
    }
    func regionTarget(_ bounds: CGRect, origin: CoreCaptureOrigin) -> CoreCaptureTarget {
        let surfaces = targets(for: origin).compactMap { target -> CoreCaptureSurface? in
            if case .display(let value) = target, origin == .synthetic || value.bounds.intersects(bounds) { return value }; return nil
        }
        return .region(bounds: bounds, surfaces: surfaces)
    }
    func loadPlatformSources(command: CoreCommandSubmission? = nil, buffer: CoreCommandBuffer? = nil) throws {
        try requireActive()
        guard !isBusy else { throw CoreCaptureError.busy }
        guard let platformDirectory else { throw CoreCaptureError.unavailable }
        platformSnapshot = nil
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil }
            do {
                let snapshot = try await platformDirectory.load()
                try self.requireActive()
                self.platformSnapshot = snapshot; self.messageKey = "capture.platform.ready"
                if let command { buffer?.acknowledge(command) }
            } catch CoreSCKCaptureDirectoryFailure.permissionRequired { self.messageKey = "capture.permissionRequired" }
            catch { self.messageKey = "capture.failed" }
        }
        messageKey = "capture.processing"
    }
    func capture(_ selection: CoreCaptureSelection, command: CoreCommandSubmission? = nil, buffer: CoreCommandBuffer? = nil) throws {
        try requireActive()
        guard !isBusy else { throw CoreCaptureError.busy }
        let provider: (any CoreCaptureProvider)?
        if selection.origin == .platform {
            guard let platformDirectory else { throw CoreCaptureError.unavailable }
            guard controlPolicyReady else { throw CoreCaptureError.controlHostNotReady }
            guard let snapshot = platformSnapshot,
                  selection.directoryGeneration == nil || selection.directoryGeneration == snapshot.generation else { throw CoreCaptureError.targetChanged }
            provider = CoreSCKPlatformCaptureProvider(directory: platformDirectory, snapshot: snapshot)
        } else {
            guard hasSyntheticSource else { throw CoreCaptureError.unavailable }
            provider = nil
        }
        try session.capture(target: selection.target, policy: policy, provider: provider, origin: selection.origin)
        let captureWork = session.work
        work = Task { [weak self] in
            await captureWork?.value
            guard let self else { return }; defer { self.work = nil }
            guard !self.isRetired else { return }
            if self.session.state == .captured, let command { buffer?.acknowledge(command) }
            self.messageKey = self.session.state == .captured ? "capture.captured" : self.session.state == .cancelled ? "capture.cancelled"
                : self.session.state == .failed(.permissionRequired) ? "capture.permissionRequired" : "capture.failed"
        }
        messageKey = "capture.processing"
    }
    func captureOwnWindow(command: CoreCommandSubmission? = nil, buffer: CoreCommandBuffer? = nil) throws {
        try requireActive()
        guard !isBusy else { throw CoreCaptureError.busy }
        guard let ownWindowSource else { throw CoreCaptureError.unavailable }
        let token = CoreCaptureCancellation(), intent = UUID()
        lastDiagnostic = nil; ownCleanup = nil
        ownIntent = intent; ownCancellation = token; ownAwaitingTarget = true
        work = Task { [weak self] in
            guard let self else { return }
            var launch: CoreCaptureLaunch?
            defer {
                if let result = launch?.finish() { self.ownCleanup = result }
                self.logOwnedDiagnostic()
                self.ownCancellation = nil; self.ownIntent = nil; self.ownAwaitingTarget = false; self.work = nil
            }
            do {
                let prepared = try await ownWindowSource(token); launch = prepared
                try token.check()
                guard self.ownIntent == intent else { return }
                self.ownAwaitingTarget = false
                try self.session.capture(target: prepared.target, policy: self.policy, provider: prepared.provider, origin: .platform)
                await self.session.work?.value
                try token.check()
                guard self.ownIntent == intent else { return }
                self.lastDiagnostic = self.session.diagnostic
                self.messageKey = self.session.state == .captured ? "capture.captured" : "capture.failed"
                if self.session.state == .captured, let command { buffer?.acknowledge(command) }
            } catch {
                if let failure = error as? CoreCaptureOwnWindowFailure {
                    self.lastDiagnostic = failure.diagnostic; self.ownCleanup = failure.cleanup
                } else { self.lastDiagnostic = error as? CoreSCKCaptureDiagnostic }
                guard self.ownIntent == intent else { return }
                self.messageKey = token.isCancelled ? "capture.cancelled" : "capture.failed"
            }
        }
        messageKey = "capture.processing"
    }
    static func diagnosticJSON(_ diagnostic: CoreSCKCaptureDiagnostic?, cleanup: CoreCaptureCleanup?) -> String? {
        var fields: [String: Any] = [:]
        if let diagnostic {
            fields["stage"] = diagnostic.stage.rawValue; fields["reason"] = diagnostic.reason.rawValue
            fields["domain"] = diagnostic.underlyingDomain; fields["code"] = diagnostic.underlyingCode
            if let expected = diagnostic.expectedFrame, let actual = diagnostic.actualFrame {
                fields["expectedFrame"] = ["x": expected.x, "y": expected.y, "width": expected.width, "height": expected.height]
                fields["actualFrame"] = ["x": actual.x, "y": actual.y, "width": actual.width, "height": actual.height]
            }
        }
        if let cleanup {
            fields["candidateClosed"] = cleanup.candidateClosed; fields["finishCount"] = cleanup.finishCount
        }
        guard !fields.isEmpty, let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    private func logOwnedDiagnostic() {
        #if AREACHAIN_QA
        if let text = Self.diagnosticJSON(lastDiagnostic, cleanup: ownCleanup) { print("capture.qa " + text) }
        #endif
    }
    func cancel() {
        guard !isRetired else { return }
        ownCancellation?.cancel(); ownIntent = nil; ownAwaitingTarget = false; session.cancel(); messageKey = "capture.cancelled"
    }
    func save(_ id: UUID, name: String? = nil, notes: String? = nil,
              command: CoreCommandSubmission? = nil, buffer: CoreCommandBuffer? = nil, previewIntent: UUID? = nil) throws {
        try requireActive()
        guard !isBusy else { throw CoreCaptureError.busy }
        guard let batch = session.captures[id] else { throw CoreCaptureError.invalidTarget }
        let frozenName = name ?? self.name, frozenNotes = notes ?? self.notes
        guard bridge.hasDraft(id) || !frozenName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CoreCaptureError.invalidResult }
        preparing.insert(id)
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil }
            do {
                let snapshots: [CapturedImportSnapshot]
                if let existing = self.prepared[id] { snapshots = existing }
                else {
                    snapshots = try await self.bridge.prepare(batch, name: frozenName, notes: frozenNotes)
                    try self.requireActive(); self.prepared[id] = snapshots
                }
                self.preparing.remove(id)
                if !self.installed.contains(id) {
                    let bridge = self.bridge, references = snapshots.map(\.reference)
                    let publish: @MainActor () async throws -> [ObjectRef] = {
                        var objects: [ObjectRef] = []
                        for reference in references {
                            guard let saved = try await bridge.publish(reference) else { throw CoreCaptureError.uncertainPublication }
                            objects.append(saved.metadata.reference.object)
                        }
                        return objects
                    }
                    let operations = try snapshots.map { item in
                        guard case .create(let value) = item.request.mutation else { throw CoreCaptureError.invalidResult }
                        return CoreResourceSaveOperation(object: value.metadata.reference.object, request: item.reference)
                    }
                    try self.session.installPublication(for: id, operations: operations, submit: publish, resolveAndRetry: publish)
                    self.installed.insert(id)
                }
                try self.session.publish(id, retry: true); await self.session.work?.value
                try self.requireActive()
                guard self.session.state == .published else { throw CoreCaptureError.uncertainPublication }
                self.messageKey = "capture.saved"
                if let command { buffer?.acknowledge(command) }
                if let last = snapshots.last, case .create(let saved) = last.request.mutation { self.onPublished?(saved, previewIntent) }
                do { try await self.refreshFirstPage() }
                catch { self.messageKey = "capture.refreshFailed" }
            } catch {
                if !self.bridge.hasProtectedPreparation(id) {
                    self.preparing.remove(id); self.messageKey = "capture.failed"
                } else { self.messageKey = "capture.uncertain" }
            }
        }
        messageKey = "capture.preparing"
    }
    func canDiscard(_ id: UUID) -> Bool { !isRetired && !isBusy && !preparing.contains(id) && prepared[id] == nil }
    func discard(_ id: UUID) throws {
        try requireActive()
        guard !isBusy, !preparing.contains(id), prepared[id] == nil else { throw CoreCaptureError.uncertainPublication }
        try bridge.discard(id); try session.discard(id); messageKey = "capture.cancelled"
    }
    func reload(more: Bool = false, expectedGeneration: UUID? = nil, command: CoreCommandSubmission? = nil,
                buffer: CoreCommandBuffer? = nil) throws {
        try requireActive()
        guard !isBusy else { throw CoreCaptureError.busy }
        if let expectedGeneration, expectedGeneration != listGeneration { throw CoreCaptureError.invalidTarget }
        guard !more || next != nil else { throw CoreCaptureError.invalidTarget }
        let after = more ? next : nil
        if !more { listGeneration = UUID() }
        let generation = listGeneration
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil }
            do {
                let page = try await self.bridge.page(after: after)
                guard !self.isRetired, self.listGeneration == generation else { return }
                self.journals = more ? self.journals + page.items : page.items
                self.listGeneration = UUID()
                self.next = page.next; self.reconcilePreparations(); self.messageKey = "capture.ready"
                if let command { buffer?.acknowledge(command) }
            } catch { self.messageKey = "capture.failed" }
        }
        messageKey = "capture.processing"
    }
    private func refreshFirstPage() async throws {
        let page = try await bridge.page()
        try requireActive()
        listGeneration = UUID(); journals = page.items; next = page.next; reconcilePreparations()
    }
    private func reconcilePreparations() {
        for id in session.captures.keys {
            if let values = bridge.preparedSnapshots(id) { prepared[id] = values; preparing.remove(id) }
        }
    }
    func recover(_ reference: CommitRequestRef, retry: Bool, command: CoreCommandSubmission? = nil, buffer: CoreCommandBuffer? = nil,
                 previewIntent: UUID? = nil) throws {
        try requireActive()
        guard !isBusy else { throw CoreCaptureError.busy }
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil }
            do {
                let saved = try await self.bridge.publish(reference, retry: retry)
                try self.requireActive()
                guard let saved else { self.messageKey = "capture.unverified"; return }
                self.reconcilePreparations()
                self.messageKey = "capture.saved"; self.onPublished?(saved, previewIntent)
                if let command { buffer?.acknowledge(command) }
                do { try await self.refreshFirstPage() }
                catch { self.messageKey = "capture.refreshFailed" }
            } catch { self.messageKey = "capture.uncertain" }
        }
        messageKey = "capture.processing"
    }
    func prepareToClose() -> Bool {
        guard !isBusy, preparing.isEmpty else { messageKey = "capture.uncertain"; return false }
        guard session.captures.keys.allSatisfy({ prepared[$0] != nil }) else { messageKey = "capture.unsaved"; return false }
        return true
    }
}

@MainActor private final class CoreCaptureControlReference {
    weak var window: NSWindow?
    init(_ window: NSWindow) { self.window = window }
}
