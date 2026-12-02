import AppKit
import ApplicationCore
import CoreContracts
import Foundation
@testable import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct OrdinaryLibraryStartupTests {
    @Test func anUnmountedHostCannotAcknowledgeSearchFocusOrOpenItsSlot() throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), delegate = AppDelegate()
        let host = try candidate(fixture, delegate: delegate)
        defer {
            if let suite = host.session.preferences?.ordinaryWindowSuite {
                UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            }
        }
        let session = host.session
        #expect(host.window.hostedWindow == nil && session.registry.action(for: CoreSearchFocusAction.actionID) == nil)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/focus-search", in: session))
        #expect(session.commandBuffer.text == "/focus-search" && session.workspace == nil && session.work == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.libraryRoot.path).isEmpty)
    }

    @Test func candidateRequiresPreferencesFromTheSeparateNamedDomainFactory() throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), delegate = AppDelegate()
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let standardHandle = AppPreferences(defaults: UserDefaults())
        #expect(standardHandle.ordinaryWindowSuite == nil)
        #expect(throws: AppLaunchPolicy.Rejection.self) {
            _ = try delegate.installOrdinaryWorkspaceCandidate(slot: fixture.slot, preferences: standardHandle, registry: registry)
        }
        let first = try AppPreferences.ordinaryWindow(), second = try AppPreferences.ordinaryWindow()
        let firstSuite = try #require(first.ordinaryWindowSuite), secondSuite = try #require(second.ordinaryWindowSuite)
        #expect(firstSuite != secondSuite)
        let firstDomain = try #require(UserDefaults(suiteName: firstSuite)), secondDomain = try #require(UserDefaults(suiteName: secondSuite))
        defer {
            firstDomain.removePersistentDomain(forName: firstSuite)
            secondDomain.removePersistentDomain(forName: secondSuite)
        }
        first.language = .chinese
        #expect(firstDomain.persistentDomain(forName: firstSuite)?[AppPreferences.languageKey] as? String == "chinese")
        #expect(secondDomain.persistentDomain(forName: secondSuite)?[AppPreferences.languageKey] == nil)
        _ = try delegate.installOrdinaryWorkspaceCandidate(slot: fixture.slot, preferences: first, registry: registry)
    }
    @Test func busyAndAmbiguousCandidateDoNotMountOrCreateAFallback() async throws {
        let f = try OrdinaryLibraryWorkspaceFixture(), delegate = AppDelegate()
        let host = try candidate(f, delegate: delegate)
        #expect(host.window.hostedWindow == nil)
        let locked = try f.slot.createAndOpen()
        let originalEntries = try Set(FileManager.default.contentsOfDirectory(atPath: f.libraryRoot.path))
        let open = "/library open"
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(open, in: host.session))
        await host.session.work?.value
        #expect(host.session.workspace == nil && host.session.messageKey == "library.busy")
        #expect(host.session.commandBuffer.text == open)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: f.libraryRoot.path)) == originalEntries)
        try locked.store.close()
        let additional = try OrdinaryLocalLibrary.synthetic(root: f.libraryRoot, library: .fresh())
        try additional.create()
        #expect(!OrdinaryLibraryWorkspaceFixture.submit(open, in: host.session))
        await host.session.work?.value
        #expect(host.session.workspace == nil && host.session.messageKey == "library.ambiguous")
        #expect(host.session.commandBuffer.text == open && host.window.hostedWindow == nil)
    }

    @Test func delegateQuitAndLibraryClosePreservePendingReceiptAndNeverConfirmLegacyDiary() async throws {
        let f = try OrdinaryLibraryWorkspaceFixture(), delegate = AppDelegate()
        let host = try candidate(f, delegate: delegate)
        var legacyCalls = 0
        delegate.presentQuitConfirmation = { _ in legacyCalls += 1; return .alertFirstButtonReturn }
        delegate.prepareWorkspaceTermination = { legacyCalls += 1; return true }
        let session = host.session
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: session))
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateCancel)
        await session.work?.value
        let workspace = try #require(session.workspace)
        let pending = try await makePendingHistory(in: session)
        let history = try #require(workspace.businessHistory)
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateCancel)
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
        #expect(session.workspace === workspace && history.pending == pending && legacyCalls == 0)
        workspace.invokeBusinessHistory(.resolve, reference: pending.reference)
        await history.work?.value
        #expect(history.pending == nil)
        workspace.tasks.createTitle = "Unsent draft"
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateCancel)
        #expect(workspace.tasks.createTitle == "Unsent draft")
        workspace.tasks.createTitle = ""
        session.commandBuffer.text = ""
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateNow)
        #expect(session.workspace == nil && legacyCalls == 0)
        let reopened = try f.slot.openExisting()
        try reopened.store.close()
    }

    @Test func menuQuitUsesOneConfirmationAndPreservesTheUnconfirmedRequest() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), delegate = AppDelegate()
        let host = try candidate(fixture, delegate: delegate), session = host.session
        delegate.terminationPolicy = .application
        let menu = NSMenu(ordinaryWorkspace: delegate)
        var replies: [NSApplication.TerminateReply] = [], prompts = 0
        _ = OrdinaryLibraryWorkspaceFixture.submit("/library create", in: session)
        await session.work?.value
        let pending = try await makePendingHistory(in: session)
        let workspace = try #require(session.workspace)
        let history = try #require(workspace.businessHistory)
        let input = "Later search input"
        session.commandBuffer.text = input
        delegate.invokeTermination = { [unowned delegate] in replies.append(delegate.applicationShouldTerminate(NSApp)) }
        delegate.presentQuitConfirmation = { _ in prompts += 1; return .alertSecondButtonReturn }
        try menu.choose(.quit)
        #expect(replies == [.terminateCancel] && prompts == 1)
        #expect(session.workspace === workspace && history.pending == pending && session.commandBuffer.text == input)

        delegate.presentQuitConfirmation = { [weak menu] _ in
            prompts += 1
            do { try menu?.choose(.quit) } catch { Issue.record(error) }
            return .alertFirstButtonReturn
        }
        try menu.choose(.quit)
        #expect(replies == [.terminateCancel, .terminateCancel, .terminateCancel] && prompts == 2)
        #expect(session.workspace === workspace && history.pending == pending && session.commandBuffer.text == input)
        workspace.invokeBusinessHistory(.resolve, reference: pending.reference)
        await history.work?.value
        try #require(history.pending == nil)
        session.commandBuffer.text = ""
        delegate.presentQuitConfirmation = { _ in prompts += 1; return .alertFirstButtonReturn }
        try menu.choose(.quit)
        #expect(replies.last == .terminateNow && prompts == 3 && session.workspace == nil)
    }

    private func makePendingHistory(in session: OrdinaryLibraryWorkspaceSession) async throws -> BusinessHistoryCommand {
        let workspace = try #require(session.workspace)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/task create \"Pending fixture\"", in: session))
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/task priority \"Pending fixture\" --priority p3", in: session))
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/history", in: session))
        let history = try #require(workspace.businessHistory)
        await history.work?.value
        let snapshot = try #require(history.snapshot)
        workspace.installBusinessHistory(UnsettledHistoryReceipt(snapshot: snapshot))
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/undo", in: session))
        await history.work?.value
        return try #require(history.pending)
    }

    @Test func applicationAssemblyDoesNotOpenOrCreateTheLibraryAndFailsBeforeMountingEitherDependency() throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture()
        let registry = WindowRegistry(activationPolicyHandler: { _ in })
        let before = try FileManager.default.contentsOfDirectory(atPath: fixture.libraryRoot.path)
        var calls: [String] = []
        #expect(throws: OrdinaryWorkspaceLaunchFailure.source) {
            try OrdinaryLibraryWorkspaceHost.assemble(slot: {
                calls.append("slot"); throw OrdinaryWorkspaceLaunchFailure.source
            }, preferences: { calls.append("preferences"); return try AppPreferences.ordinaryWindow() }, registry: registry)
        }
        #expect(calls == ["slot"])
        #expect(throws: OrdinaryWorkspaceLaunchFailure.preferences) {
            try OrdinaryLibraryWorkspaceHost.assemble(slot: {
                calls.append("slot"); return fixture.slot
            }, preferences: { calls.append("preferences"); throw OrdinaryWorkspaceLaunchFailure.preferences }, registry: registry)
        }
        #expect(calls == ["slot", "slot", "preferences"])
        #expect(registry.windows.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.libraryRoot.path) == before)
    }

    @Test func applicationQuitCommandUsesTheSameSessionAndPreservesUnsavedEdits() async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), delegate = AppDelegate()
        let host = try candidate(fixture, delegate: delegate)
        let session = host.session
        var confirmations = 0
        session.installApplicationQuit { [weak session] command in
            confirmations += 1
            return session?.prepareToTerminate(command: command) ?? false
        }
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: session))
        await session.work?.value
        let workspace = try #require(session.workspace)
        workspace.tasks.createTitle = "Unsent"
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/app quit", in: session))
        #expect(session.workspace === workspace && workspace.tasks.createTitle == "Unsent")
        #expect(session.commandBuffer.text == "/app quit")
        workspace.tasks.createTitle = ""
        session.commandBuffer.text = "/task create Later"
        #expect(!session.prepareToTerminate(command: session.commandBuffer.capture(session.commandBuffer.text)))
        #expect(session.workspace === workspace)
        #expect(OrdinaryLibraryWorkspaceFixture.submit("/应用 退出", in: session))
        #expect(session.workspace == nil && session.commandBuffer.text.isEmpty && confirmations == 2)
        session.commandBuffer.text = "/应用 退出"
        #expect(session.submit() && session.commandBuffer.text.isEmpty && confirmations == 3)
    }

    enum QuitInterruption: CaseIterable, Sendable { case unchanged, laterQuery, retyped, reopened, afterInvocation }

    @Test(arguments: QuitInterruption.allCases)
    func scheduledApplicationQuitDoesNotConsumeNewInputOrAnotherSession(interruption: QuitInterruption) async throws {
        let fixture = try OrdinaryLibraryWorkspaceFixture(), delegate = AppDelegate()
        let host = try candidate(fixture, delegate: delegate)
        delegate.terminationPolicy = .application
        delegate.installOrdinaryApplicationQuit()
        var scheduled: (@MainActor @Sendable () -> Void)?
        var confirmed = 0
        var replies: [NSApplication.TerminateReply] = []
        let session = host.session
        delegate.scheduleTermination = { scheduled = $0 }
        delegate.presentQuitConfirmation = { _ in confirmed += 1; return .alertFirstButtonReturn }
        delegate.invokeTermination = { [unowned delegate] in
            if interruption == .afterInvocation { session.commandBuffer.text = "later during termination" }
            replies.append(delegate.applicationShouldTerminate(NSApp))
        }
        _ = OrdinaryLibraryWorkspaceFixture.submit("/library create", in: session)
        await session.work?.value
        try #require(session.workspace != nil)
        try #require(OrdinaryLibraryWorkspaceFixture.submit("/app quit", in: session))
        #expect(session.workspace == nil && session.commandBuffer.text.isEmpty && replies.isEmpty)
        let terminate = try #require(scheduled)
        switch interruption {
        case .unchanged, .afterInvocation: break
        case .laterQuery: session.commandBuffer.text = "later plain query"
        case .retyped: session.commandBuffer.text = "changed"; session.commandBuffer.text = ""
        case .reopened:
            _ = OrdinaryLibraryWorkspaceFixture.submit("/library open", in: session)
            await session.work?.value
            try #require(session.workspace != nil)
        }
        let retainedInput = interruption == .afterInvocation ? "later during termination" : session.commandBuffer.text
        terminate()
        terminate()
        switch interruption {
        case .unchanged: #expect(replies == [.terminateNow])
        case .afterInvocation: #expect(replies == [.terminateCancel])
        case .laterQuery, .retyped, .reopened: #expect(replies.isEmpty)
        }
        #expect(session.commandBuffer.text == retainedInput && confirmed == 1)
        if interruption == .reopened {
            #expect(session.workspace != nil)
            #expect(OrdinaryLibraryWorkspaceFixture.submit("/library close", in: session))
        }
    }

    private func candidate(_ f: OrdinaryLibraryWorkspaceFixture, delegate: AppDelegate) throws -> OrdinaryLibraryWorkspaceHost {
        let prefs = try AppPreferences.ordinaryWindow()
        return try delegate.installOrdinaryWorkspaceCandidate(slot: f.slot, preferences: prefs,
                                                             registry: WindowRegistry(activationPolicyHandler: { _ in }))
    }
}

private struct UnsettledHistoryReceipt: BusinessHistoryPersistencePort {
    let snapshot: BusinessHistorySnapshot

    func readBusinessHistory() throws -> BusinessHistorySnapshot { snapshot }
    func commitBusinessHistory(_ command: BusinessHistoryCommand) throws -> CommitOutcome<BusinessHistoryApplied> {
        .indeterminate(command.reference)
    }
    func resolveBusinessHistory(_ request: CommitRequestRef) throws -> CommitOutcome<BusinessHistoryApplied>? {
        .rejected(.expectedStateMismatch)
    }
}
