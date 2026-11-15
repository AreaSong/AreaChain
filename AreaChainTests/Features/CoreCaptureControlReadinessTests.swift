import AppKit
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreCaptureControlReadinessTests {
    @Test func immediatelyVisibleUnresolvedControlHostCannotStartAPlatformCapture() async throws {
        let fixture = try PlatformActionFixture(); defer { fixture.close() }
        #expect(!fixture.command("/capture platform-sources")); await fixture.capture.work?.value
        let snapshot = try #require(fixture.capture.platformSnapshot), display = try #require(snapshot.surfaces.first)
        let host = try CoreTaskNativeHost(data: fixture.fixture.task, workspace: fixture.workspace); defer { host.close() }
        try #require(host.window.isVisible)
        #expect(!fixture.workspace.invokeCapture(.display, input: .init(target: .display(display), origin: .platform,
            directoryGeneration: snapshot.generation)))
        #expect(fixture.capture.work == nil)
        await fixture.capture.work?.value
        #expect(fixture.backend.captures.isEmpty && fixture.capture.session.captures.isEmpty)
    }
    @Test func nilBindingAndLateResolutionCannotReuseAnOldControlRegistration() throws {
        let fixture = try PlatformActionFixture(); defer { fixture.close() }
        let identity = UUID()
        #expect(fixture.capture.controlPolicyReady)
        fixture.capture.beginControlHost(identity)
        #expect(!fixture.capture.controlPolicyReady)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 80, height: 80), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.orderBack(nil); defer { window.close() }
        fixture.capture.resolveControlHost(identity, window: window)
        let id = try #require(UInt32(exactly: window.windowNumber))
        #expect(fixture.capture.controlPolicyReady && fixture.capture.policy.controlWindowIDs == [id])
        fixture.capture.resolveControlHost(identity, window: nil)
        #expect(!fixture.capture.controlPolicyReady && fixture.capture.policy.controlWindowIDs.isEmpty)
        fixture.capture.endControlHost(identity)
        fixture.capture.resolveControlHost(identity, window: window)
        #expect(fixture.capture.controlPolicyReady && fixture.capture.policy.controlWindowIDs.isEmpty)
    }

    @Test func remountedProbeKeepsItsNewBindingWhenOldWindowAndNilCallbacksArrive() throws {
        let fixture = try PlatformActionFixture(); defer { fixture.close() }
        let first = NSWindow(contentRect: .init(x: 0, y: 0, width: 80, height: 80), styleMask: [], backing: .buffered, defer: false)
        let second = NSWindow(contentRect: .init(x: 0, y: 0, width: 80, height: 80), styleMask: [], backing: .buffered, defer: false)
        first.isReleasedWhenClosed = false; second.isReleasedWhenClosed = false
        first.orderBack(nil); second.orderBack(nil); defer { first.close(); second.close() }
        let old = CoreCaptureControlWindowHost.Coordinator(capture: fixture.capture)
        let oldWindow = old.prepareResolution(first); oldWindow()
        let oldNil = old.prepareResolution(nil)
        old.finish()
        let current = CoreCaptureControlWindowHost.Coordinator(capture: fixture.capture)
        current.prepareResolution(second)(); defer { current.finish() }
        let id = try #require(UInt32(exactly: second.windowNumber))
        #expect(old.identity != current.identity && fixture.capture.controlPolicyReady)
        oldWindow(); oldNil()
        #expect(fixture.capture.controlPolicyReady && fixture.capture.policy.controlWindowIDs == [id])
    }

}
