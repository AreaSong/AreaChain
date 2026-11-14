import AppKit
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreSCKCaptureRegistrationTests {
    @Test func testingHostRefusesRegistrationBeforeAnySourceDirectoryOrCaptureCall() throws {
        let identifier = try #require(Bundle.main.bundleIdentifier)
        #expect(Bundle.main.object(forInfoDictionaryKey: "AreaChainBuildRole") as? String == "qa")
        #expect(Bundle.main.object(forInfoDictionaryKey: "AreaChainQAExecutionMode") as? String == "testing")
        let window = NSWindow(contentRect: .init(x: 100, y: 100, width: 160, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.orderFront(nil)
        try #require(window.isVisible && window.windowNumber > 0)
        do {
            _ = try CoreSCKCaptureRegistration(window: window, expectedBundleIdentifier: identifier)
            Issue.record("testing host unexpectedly accepted a platform registration")
        } catch let failure as CoreSCKCaptureDiagnostic {
            #expect(failure.stage == .registration && failure.reason == .buildUnavailable && failure.failure == .unavailable)
            #expect(failure.underlyingDomain == nil && failure.underlyingCode == nil)
        }
    }
}
