import Foundation
import ApplicationCore
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct InteractiveQASessionTests {
    private let identifier = "com.areachain.privacy-qa.interactive"

    @Test func qaIntentNeverFallsBackToProductionOrXCTestFactories() throws {
        for flag in ["--qa-session", "--qa-session=/tmp/x", "--qa-create-session=x", "--qa-typo", "--QA-session"] {
            var evidence = AppLaunchPolicy.Evidence(compiledForQA: false, schema: "1", role: "application",
                qaIdentifier: "", bundleIdentifier: "com.areachain.app", testMarkerPresent: false, testInjectionLoaded: false)
            evidence.interactiveSessionRequested = InteractiveQASessionDescriptor.hasQAIntent(in: ["app", flag])
            var calls = 0
            #expect(throws: AppLaunchPolicy.Rejection.self) {
                try AppLaunchPolicy.evaluate(evidence).construct(application: { calls += 1 }, testing: { calls += 1 })
            }
            #expect(calls == 0)
        }
        let evidence = AppLaunchPolicy.Evidence(compiledForQA: true, schema: "1", role: "qa", qaIdentifier: identifier,
            bundleIdentifier: identifier, testMarkerPresent: false, testInjectionLoaded: false,
            interactiveSessionRequested: true, interactiveBuild: true, executionMode: "interactive")
        #expect(AppLaunchPolicy.evaluate(evidence) == .interactiveQA)
        var testHost = evidence; testHost.interactiveBuild = false; testHost.executionMode = "testing"
        testHost.bundleIdentifier = "com.areachain.privacy-qa"; testHost.qaIdentifier = testHost.bundleIdentifier
        #expect(AppLaunchPolicy.evaluate(testHost) == .rejected(.interactiveSession))
        var injected = evidence; injected.testMarkerPresent = true; injected.testInjectionLoaded = true
        #expect(AppLaunchPolicy.evaluate(injected) == .rejected(.interactiveSession))
        injected.interactiveSessionRequested = false
        #expect(AppLaunchPolicy.evaluate(injected) == .rejected(.testRuntime))
        var wrongModeIdentity = evidence; wrongModeIdentity.bundleIdentifier = "com.areachain.privacy-qa"
        wrongModeIdentity.qaIdentifier = wrongModeIdentity.bundleIdentifier
        #expect(AppLaunchPolicy.evaluate(wrongModeIdentity) == .rejected(.buildIdentity))
        #expect(throws: AppLaunchPolicy.Rejection.self) {
            try AppLaunchPolicy.interactiveQA.construct(application: { Issue.record("生产工厂被调用") }, testing: {})
        }
    }

    @Test func explicitSessionRoundTripsAndRejectsWrongIdentityOrChangedRoot() throws {
        let base = try temporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let value = try InteractiveQASessionDescriptor.create(identifier: identifier, sessionID: UUID(), temporary: base)
        let path = value.root.appendingPathComponent("session.json").path
        #expect(try InteractiveQASessionDescriptor.load(path: path, identifier: identifier, temporary: base) == value)
        #expect(throws: (any Error).self) {
            try InteractiveQASessionDescriptor.load(path: path, identifier: "com.areachain.app", temporary: base)
        }
        #expect(throws: (any Error).self) {
            try InteractiveQASessionDescriptor.load(path: path, identifier: identifier, temporary: base.appendingPathComponent("other"))
        }
        try Data("{}".utf8).write(to: value.root.appendingPathComponent("session.json"))
        #expect(throws: (any Error).self) {
            try InteractiveQASessionDescriptor.load(path: path, identifier: identifier, temporary: base)
        }
    }

    @Test func createRejectsExistingDirectoryAndSymlinkWithoutTouchingTheirContents() throws {
        let base = try temporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        for link in [false, true] {
            let id = UUID(), target = base.appendingPathComponent(UUID().uuidString)
            let root = base.appendingPathComponent("AreaChain-QA-" + id.uuidString)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            let sentinel = target.appendingPathComponent("sentinel")
            try Data("keep".utf8).write(to: sentinel)
            if link { try FileManager.default.createSymbolicLink(at: root, withDestinationURL: target) }
            else { try FileManager.default.moveItem(at: target, to: root) }
            #expect(throws: (any Error).self) {
                try InteractiveQASessionDescriptor.create(identifier: identifier, sessionID: id, temporary: base)
            }
            let retained = (link ? target : root)
            #expect(try Data(contentsOf: retained.appendingPathComponent("sentinel")) == Data("keep".utf8))
            #expect(!FileManager.default.fileExists(atPath: retained.appendingPathComponent("session.json").path))
        }
    }

    @Test func unsupportedOrExtraArgumentsRejectBeforeCreatingAnySession() throws {
        for arguments in [["app", "--qa-session=x"], ["app", "--qa-typo", "x"],
                          ["app", "--qa-create-session", UUID().uuidString, "--extra"],
                          ["app", "--qa-session", "/x", "--qa-session", "/y"],
                          ["app", "--qa-create-session", "not-a-uuid"]] {
            #expect(throws: (any Error).self) {
                try InteractiveQASessionDescriptor.request(in: arguments, identifier: identifier)
            }
        }
    }

    @Test func sharedMarkerRoundTripsWithoutReplacingExistingFixtureContents() throws {
        let base = try temporaryBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let value = try InteractiveQASessionDescriptor.create(identifier: identifier, sessionID: UUID(), temporary: base)
        let file = value.root.appendingPathComponent("session.json")
        let bytes = try Data(contentsOf: file)
        let marker = try JSONDecoder().decode(InteractiveQASessionMarker.self, from: bytes)
        #expect(marker == value && marker.libraryID == value.libraryID)
        let loaded = try InteractiveQASessionDescriptor.load(path: file.path, identifier: identifier, temporary: base)
        #expect(loaded == marker)
        let retained = try Data(contentsOf: file)
        #expect(retained == bytes)
    }
    @Test func ordinaryTestingCannotUseTheRuntimeDefaultSessionBase() throws {
        #expect(throws: (any Error).self) {
            try InteractiveQASessionDescriptor.request(in: ["app", "--qa-create-session", UUID().uuidString], identifier: identifier)
        }
    }

    private func temporaryBase() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AreaChain-QA-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }
}
