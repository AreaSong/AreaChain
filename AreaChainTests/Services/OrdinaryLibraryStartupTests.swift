import AppKit
import ApplicationCore
import CoreContracts
import Foundation
@testable import LocalData
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct OrdinaryLibraryStartupTests {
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
        delegate.confirmDiaryTermination = { legacyCalls += 1; return true }
        let session = host.session
        #expect(!OrdinaryLibraryWorkspaceFixture.submit("/library create", in: session))
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateCancel)
        await session.work?.value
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
        let pending = try #require(history.pending)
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
