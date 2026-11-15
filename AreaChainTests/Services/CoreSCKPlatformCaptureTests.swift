import CoreGraphics
import Foundation
import ScreenCaptureKit
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct CoreSCKPlatformCaptureTests {
    private let limits = CoreCaptureLimits(maximumPixels: 100_000, maximumDimension: 1_000)

    @Test func testingHostHardRefusesSystemBackendBeforePermissionOrSourceRead() async throws {
        #expect(Bundle.main.object(forInfoDictionaryKey: "AreaChainQAExecutionMode") as? String == "testing")
        let backend = CoreSCKSystemCaptureBackend()
        #expect(throws: CoreCaptureError.unavailable) { try backend.validateRuntime() }
        #expect(!backend.permissionGranted())
        await #expect(throws: CoreCaptureError.unavailable) { _ = try await CoreSCKCaptureDirectory(backend: backend).load() }
    }

    @Test(arguments: [1, 2])
    func fractionalDisplayConfigurationUsesLogicalCropAndTheWholeCeilRaster(scale: Int) throws {
        let display = CoreSCKDisplayFact(id: 1, bounds: .init(x: -100, y: 0, width: 100, height: 100),
            pixelWidth: 100 * scale, pixelHeight: 100 * scale)
        let request = CoreSCKFrameRequest.display(display,
            captureBounds: .init(x: -89.75, y: 20, width: 10.25, height: 10), excludedWindowIDs: [])
        let configuration = try CoreSCKSystemCaptureBackend.configuration(for: request, limits: limits)
        #expect(configuration.sourceRect == CGRect(x: 10.25, y: 20, width: 10.25, height: 10))
        #expect(configuration.width == (scale == 1 ? 11 : 21) && configuration.height == 10 * scale)
        #expect(!configuration.preservesAspectRatio && !configuration.showsCursor && !configuration.capturesAudio)
        let window = CoreSCKFrameRequest.window(Self.facts().windows[0])
        let independent = try CoreSCKSystemCaptureBackend.configuration(for: window, limits: limits)
        #expect(independent.width == 20 && independent.height == 20 && independent.sourceRect == .zero)
        #expect(independent.ignoreShadowsSingleWindow && !independent.includeChildWindows && !independent.preservesAspectRatio)
    }

    @Test func initializationIsInertAndMissingPermissionNeverReadsOrCaptures() async throws {
        let backend = CoreSCKPlatformFake(facts: Self.facts())
        let directory = CoreSCKCaptureDirectory(backend: backend)
        #expect(backend.readCount == 0 && backend.permissionChecks == 0 && backend.requests.isEmpty)
        backend.granted = false
        await #expect(throws: CoreSCKCaptureDirectoryFailure.permissionRequired) { _ = try await directory.load() }
        #expect(backend.readCount == 0 && backend.requests.isEmpty)
    }

    @Test func fullDisplayUsesFrozenPixelsAndOnlyExplicitOwnedControlExclusions() async throws {
        let backend = CoreSCKPlatformFake(facts: Self.facts(), images: [try Self.image(width: 100, height: 100)])
        let directory = CoreSCKCaptureDirectory(backend: backend), snapshot = try await directory.load()
        let surface = try #require(snapshot.surfaces.first)
        let request = CoreCaptureRequest(id: UUID(), target: .display(surface), policy: .init(controlWindowIDs: [77]))
        let result = try await CoreSCKPlatformCaptureProvider(directory: directory, snapshot: snapshot)
            .capture(request, limits: limits, cancellation: .init())
        #expect(result.request == request && result.frames.count == 1)
        let pixels = try #require(result.frames.first)
        #expect(pixels.image.width == 100 && pixels.image.height == 100)
        #expect(pixels.pieces.first?.nativeID == 1 && pixels.pieces.first?.isWindow == false)
        #expect(backend.requests == [.display(Self.facts().displays[0], captureBounds: surface.bounds, excludedWindowIDs: [77])])
        #expect(backend.requests.first?.localSourceRect == CGRect(x: 0, y: 0, width: 100, height: 100))
    }

    @Test func crossDisplayRegionReadsOnlyIntersectionsAndReturnsOneMappedCanvas() async throws {
        let backend = CoreSCKPlatformFake(facts: Self.facts(), images: [try Self.image(width: 10, height: 10), try Self.image(width: 20, height: 20)])
        let directory = CoreSCKCaptureDirectory(backend: backend), snapshot = try await directory.load()
        let bounds = CGRect(x: -10, y: 20, width: 20, height: 10)
        let request = CoreCaptureRequest(id: UUID(), target: .region(bounds: bounds, surfaces: snapshot.surfaces), policy: .init(controlWindowIDs: [77]))
        let result = try await CoreSCKPlatformCaptureProvider(directory: directory, snapshot: snapshot)
            .capture(request, limits: limits, cancellation: .init())
        let frame = try #require(result.frames.first)
        #expect(result.frames.count == 1 && frame.image.width == 40 && frame.image.height == 20)
        #expect(backend.requests.map(\.localSourceRect) == [CGRect(x: 90, y: 20, width: 10, height: 10), CGRect(x: 0, y: 20, width: 10, height: 10)])
        #expect(frame.pieces.map(\.sourceRect) == [CGRect(x: 90, y: 20, width: 10, height: 10), CGRect(x: 0, y: 40, width: 20, height: 20)])
        #expect(frame.pieces.map(\.outputRect) == [CGRect(x: 0, y: 0, width: 20, height: 20), CGRect(x: 20, y: 0, width: 20, height: 20)])
        #expect(frame.pieces.map(\.sourceScaleX) == [1, 2] && frame.outputPixelsPerPoint == 2)
    }

    @Test func windowContentExtentDoesNotBorrowTheOuterIdentityFrameScale() async throws {
        let nativeScale = 2.0
        let captureContentSize = CGSize(width: 80, height: 80)
        let fact = CoreSCKWindowFact(id: 77, processID: ProcessInfo.processInfo.processIdentifier,
            identityFrame: .init(x: 5, y: 6, width: 100, height: 100),
            captureContentRect: .init(x: 8, y: 12, width: 80, height: 80), nativeScale: nativeScale, pixelWidth: 160, pixelHeight: 160)
        let backend = CoreSCKPlatformFake(facts: .init(displays: [], windows: [fact]), images: [try Self.image(width: 160, height: 160)])
        let directory = CoreSCKCaptureDirectory(backend: backend), snapshot = try await directory.load()
        let target = CoreCaptureTarget.window(try #require(snapshot.windows.first))
        let result = try await CoreSCKPlatformCaptureProvider(directory: directory, snapshot: snapshot)
            .capture(.init(id: UUID(), target: target, policy: .init()), limits: limits, cancellation: .init())
        let frame = try #require(result.frames.first), piece = try #require(frame.pieces.first)
        #expect(backend.requests == [.window(fact)])
        #expect(fact.captureContentRect.origin == CGPoint(x: 8, y: 12))
        #expect(snapshot.windows.first?.bounds == fact.identityFrame)
        #expect(piece.sourceRect == CGRect(x: 0, y: 0, width: 160, height: 160) && piece.outputRect == piece.sourceRect)
        #expect(piece.transform == .identity)
        #expect(piece.sourceScaleX == nativeScale && piece.sourceScaleY == nativeScale)
        #expect(frame.outputPixelsPerPoint == nativeScale)
        let actualWidth: Double = Double(frame.image.width) / frame.outputPixelsPerPoint
        let actualHeight: Double = Double(frame.image.height) / frame.outputPixelsPerPoint
        let expectedWidth = Double(captureContentSize.width), expectedHeight = Double(captureContentSize.height)
        let originalWidthComparison = Double(frame.image.width) / frame.outputPixelsPerPoint == captureContentSize.width
        let originalHeightComparison = Double(frame.image.height) / frame.outputPixelsPerPoint == captureContentSize.height
        let evidence: [String: Any] = [
            "types": ["pixels": String(reflecting: type(of: frame.image.width)),
                "scale": String(reflecting: type(of: frame.outputPixelsPerPoint)), "quotient": String(reflecting: type(of: actualWidth)),
                "originalExpected": String(reflecting: type(of: captureContentSize.width)), "convertedExpected": String(reflecting: type(of: expectedWidth))],
            "operands": ["width": frame.image.width, "height": frame.image.height,
                "scale17": String(format: "%.17g", frame.outputPixelsPerPoint), "scaleBitsHex": String(frame.outputPixelsPerPoint.bitPattern, radix: 16)],
            "width": ["quotient17": String(format: "%.17g", actualWidth), "quotientBitPatternHex": String(actualWidth.bitPattern, radix: 16),
                "expected17": String(format: "%.17g", expectedWidth), "expectedBitPatternHex": String(expectedWidth.bitPattern, radix: 16),
                "mixedComparison": originalWidthComparison, "exactDoubleComparison": actualWidth == expectedWidth],
            "height": ["quotient17": String(format: "%.17g", actualHeight), "quotientBitPatternHex": String(actualHeight.bitPattern, radix: 16),
                "expected17": String(format: "%.17g", expectedHeight), "expectedBitPatternHex": String(expectedHeight.bitPattern, radix: 16),
                "mixedComparison": originalHeightComparison, "exactDoubleComparison": actualHeight == expectedHeight]
        ]
        Attachment.record(try JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys]), named: "window-content-exact-double-evidence.json")
        #expect(actualWidth == expectedWidth)
        #expect(actualHeight == expectedHeight)
    }

    @Test(arguments: ["identity", "content-origin", "content-extent", "native-scale"], [false, true])
    func everyFrozenWindowFactIsCheckedBeforeAndAfterPixels(change: String, afterPixels: Bool) async throws {
        let fact = Self.windowFact(), changed = Self.windowFact(change)
        let backend = CoreSCKPlatformFake(facts: .init(displays: [], windows: [fact]), images: [try Self.image(width: 160, height: 160)])
        let directory = CoreSCKCaptureDirectory(backend: backend), snapshot = try await directory.load()
        backend.updates[afterPixels ? 3 : 2] = .init(displays: [], windows: [changed])
        let session = CoreCaptureSession(provider: CoreSCKPlatformCaptureProvider(directory: directory, snapshot: snapshot), limits: limits)
        try session.capture(target: .window(try #require(snapshot.windows.first)), policy: .init())
        await session.work?.value
        #expect(session.state == .failed(.targetChanged) && session.captures.isEmpty)
        #expect(backend.requests.count == (afterPixels ? 1 : 0))
    }

    @Test func fractionalWindowKeepsTheRawContentRangeRatherThanInferringItFromCeilPixels() async throws {
        let fact = CoreSCKWindowFact(id: 77, processID: ProcessInfo.processInfo.processIdentifier,
            identityFrame: .init(x: 5, y: 6, width: 100, height: 100),
            captureContentRect: .init(x: 7.5, y: 11.25, width: 80.25, height: 40.125), nativeScale: 2, pixelWidth: 161, pixelHeight: 81)
        let backend = CoreSCKPlatformFake(facts: .init(displays: [], windows: [fact]), images: [try Self.image(width: 161, height: 81)])
        let directory = CoreSCKCaptureDirectory(backend: backend), snapshot = try await directory.load()
        let target = CoreCaptureTarget.window(try #require(snapshot.windows.first))
        let result = try await CoreSCKPlatformCaptureProvider(directory: directory, snapshot: snapshot)
            .capture(.init(id: UUID(), target: target, policy: .init()), limits: limits, cancellation: .init())
        let frame = try #require(result.frames.first), piece = try #require(frame.pieces.first)
        #expect(frame.image.width == 161 && frame.image.height == 81 && frame.outputPixelsPerPoint == 2)
        #expect(piece.sourceScaleX == 2 && piece.sourceScaleY == 2 && piece.transform == .identity)
        #expect(piece.sourceRect == CGRect(x: 0, y: 0, width: 160.5, height: 80.25) && piece.outputRect == piece.sourceRect)
        #expect(piece.sourceRect.width / frame.outputPixelsPerPoint == 80.25)
        #expect(backend.requests == [.window(fact)] && fact.captureContentRect.origin == CGPoint(x: 7.5, y: 11.25))
        let configuration = try CoreSCKSystemCaptureBackend.configuration(for: .window(fact), limits: limits)
        #expect(configuration.width == 161 && configuration.height == 81 && configuration.sourceRect == .zero)
    }

    @Test func contradictoryWindowPixelAndContentFactsAreRejected() async throws {
        let fact = CoreSCKWindowFact(id: 77, processID: ProcessInfo.processInfo.processIdentifier,
            identityFrame: .init(x: 5, y: 6, width: 100, height: 100),
            captureContentRect: .init(x: 0, y: 0, width: 80, height: 80), nativeScale: 2, pixelWidth: 200, pixelHeight: 200)
        let backend = CoreSCKPlatformFake(facts: .init(displays: [], windows: [fact]))
        await #expect(throws: CoreSCKCaptureDirectoryFailure.invalidDirectory) {
            _ = try await CoreSCKCaptureDirectory(backend: backend).load()
        }
        #expect(throws: CoreSCKCaptureDirectoryFailure.invalidDirectory) {
            _ = try CoreSCKSystemCaptureBackend.configuration(for: .window(fact), limits: limits)
        }
        #expect(backend.requests.isEmpty)
    }

    @Test func explicitWindowKeepsItsIdentityEvenWhenItIsListedAsAControl() async throws {
        let backend = CoreSCKPlatformFake(facts: Self.facts(), images: [try Self.image(width: 20, height: 20)])
        let directory = CoreSCKCaptureDirectory(backend: backend), snapshot = try await directory.load()
        let window = try #require(snapshot.windows.first)
        let request = CoreCaptureRequest(id: UUID(), target: .window(window), policy: .init(controlWindowIDs: [77]))
        let result = try await CoreSCKPlatformCaptureProvider(directory: directory, snapshot: snapshot)
            .capture(request, limits: limits, cancellation: .init())
        #expect(backend.requests == [.window(Self.facts().windows[0])])
        #expect(backend.requests.first?.localSourceRect == nil)
        #expect(result.frames.first?.pieces.first?.nativeID == window.id && result.frames.first?.pieces.first?.isWindow == true)
    }

    @Test(arguments: ["bounds", "pixels", "missing", "pid", "new-display"])
    func changedSelectionIsRefusedBeforeAnyPixelRead(change: String) async throws {
        let backend = CoreSCKPlatformFake(facts: Self.facts())
        let directory = CoreSCKCaptureDirectory(backend: backend), snapshot = try await directory.load()
        backend.updates[2] = Self.changed(change)
        let target: CoreCaptureTarget
        if change == "pid" { target = .window(try #require(snapshot.windows.first)) }
        else { target = .region(bounds: .init(x: -10, y: 20, width: 20, height: 10), surfaces: snapshot.surfaces) }
        let session = CoreCaptureSession(provider: CoreSCKPlatformCaptureProvider(directory: directory, snapshot: snapshot), limits: limits)
        try session.capture(target: target, policy: .init()); await session.work?.value
        #expect(session.captures.isEmpty && backend.requests.isEmpty)
        if case .failed = session.state {} else { Issue.record("Changed source must fail before pixel acquisition") }
    }

    @Test func postcheckChangeDropsEveryPreviouslyReadPiece() async throws {
        let backend = CoreSCKPlatformFake(facts: Self.facts(), images: [try Self.image(width: 10, height: 10), try Self.image(width: 20, height: 20)])
        let directory = CoreSCKCaptureDirectory(backend: backend), snapshot = try await directory.load()
        backend.updates[3] = Self.changed("bounds")
        let session = CoreCaptureSession(provider: CoreSCKPlatformCaptureProvider(directory: directory, snapshot: snapshot), limits: limits)
        try session.capture(target: .region(bounds: .init(x: -10, y: 20, width: 20, height: 10), surfaces: snapshot.surfaces), policy: .init())
        await session.work?.value
        #expect(session.state == .failed(.targetChanged) && session.captures.isEmpty && backend.requests.count == 2)
    }

    @Test func secondSourceFailureDoesNotPublishTheFirstSource() async throws {
        let backend = CoreSCKPlatformFake(facts: Self.facts(), images: [try Self.image(width: 10, height: 10)])
        let directory = CoreSCKCaptureDirectory(backend: backend), snapshot = try await directory.load()
        backend.failCapture = 2
        let session = CoreCaptureSession(provider: CoreSCKPlatformCaptureProvider(directory: directory, snapshot: snapshot), limits: limits)
        try session.capture(target: .region(bounds: .init(x: -10, y: 20, width: 20, height: 10), surfaces: snapshot.surfaces), policy: .init())
        await session.work?.value
        #expect(session.state == .failed(.unavailable) && session.captures.isEmpty && backend.requests.count == 2)
    }

    @Test func cancellationAndPermissionLossStopWithoutAnotherSourceRead() async throws {
        let backend = CoreSCKPlatformFake(facts: Self.facts(), images: [try Self.image(width: 10, height: 10)])
        let directory = CoreSCKCaptureDirectory(backend: backend), snapshot = try await directory.load()
        backend.cancelCapture = 1
        let provider = CoreSCKPlatformCaptureProvider(directory: directory, snapshot: snapshot)
        let request = CoreCaptureRequest(id: UUID(),
            target: .region(bounds: .init(x: -10, y: 20, width: 20, height: 10), surfaces: snapshot.surfaces), policy: .init())
        await #expect(throws: CoreCaptureError.cancelled) { _ = try await provider.capture(request, limits: limits, cancellation: .init()) }
        #expect(backend.requests.count == 1)
        backend.granted = false
        let reads = backend.readCount
        await #expect(throws: CoreSCKCaptureDirectoryFailure.permissionRequired) {
            _ = try await provider.capture(request, limits: limits, cancellation: .init())
        }
        #expect(backend.readCount == reads && backend.requests.count == 1)
    }

    @Test func staleSnapshotIncompleteRegionAndForeignControlNeverCapture() async throws {
        let backend = CoreSCKPlatformFake(facts: Self.facts())
        let directory = CoreSCKCaptureDirectory(backend: backend), first = try await directory.load()
        let provider = CoreSCKPlatformCaptureProvider(directory: directory, snapshot: first)
        let refreshed = try await directory.load()
        let target = CoreCaptureTarget.display(try #require(first.surfaces.first))
        await #expect(throws: CoreSCKCaptureDirectoryFailure.staleSnapshot) {
            _ = try await provider.capture(.init(id: UUID(), target: target, policy: .init()), limits: limits, cancellation: .init())
        }
        let fresh = CoreSCKPlatformCaptureProvider(directory: directory, snapshot: refreshed)
        let region = CoreCaptureTarget.region(bounds: .init(x: -10, y: 20, width: 20, height: 10), surfaces: [try #require(refreshed.surfaces.first)])
        await #expect(throws: CoreCaptureError.targetChanged) {
            _ = try await fresh.capture(.init(id: UUID(), target: region, policy: .init()), limits: limits, cancellation: .init())
        }
        await #expect(throws: CoreCaptureError.invalidTarget) {
            _ = try await fresh.capture(.init(id: UUID(), target: .display(refreshed.surfaces[0]), policy: .init(controlWindowIDs: [999])),
                limits: limits, cancellation: .init())
        }
        #expect(backend.requests.isEmpty)
    }

    @Test func malformedDirectoryAndWrongImageSizeCannotBecomeSuccessfulCaptures() async throws {
        let facts = Self.facts()
        let backend = CoreSCKPlatformFake(facts: .init(displays: facts.displays + [facts.displays[0]], windows: facts.windows))
        let directory = CoreSCKCaptureDirectory(backend: backend)
        await #expect(throws: CoreSCKCaptureDirectoryFailure.invalidDirectory) { _ = try await directory.load() }
        backend.facts = facts; backend.images = [try Self.image(width: 99, height: 100)]
        let snapshot = try await directory.load()
        let target = CoreCaptureTarget.display(snapshot.surfaces[0])
        await #expect(throws: CoreCaptureError.invalidResult) {
            _ = try await CoreSCKPlatformCaptureProvider(directory: directory, snapshot: snapshot)
                .capture(.init(id: UUID(), target: target, policy: .init()), limits: limits, cancellation: .init())
        }
    }

    private static func windowFact(_ change: String = "") -> CoreSCKWindowFact {
        .init(id: 77, processID: ProcessInfo.processInfo.processIdentifier,
            identityFrame: .init(x: 5, y: 6, width: change == "identity" ? 101 : 100, height: 100),
            captureContentRect: .init(x: change == "content-origin" ? 9 : 8, y: 12, width: change == "content-extent" ? 81 : 80, height: 80),
            nativeScale: change == "native-scale" ? 1 : 2,
            pixelWidth: change == "content-extent" ? 162 : change == "native-scale" ? 80 : 160,
            pixelHeight: change == "native-scale" ? 80 : 160)
    }
    private static func facts() -> CoreSCKDirectoryFacts {
        .init(displays: [
            .init(id: 1, bounds: .init(x: -100, y: 0, width: 100, height: 100), pixelWidth: 100, pixelHeight: 100),
            .init(id: 2, bounds: .init(x: 0, y: 0, width: 100, height: 100), pixelWidth: 200, pixelHeight: 200)
        ], windows: [.init(id: 77, processID: ProcessInfo.processInfo.processIdentifier,
            identityFrame: .init(x: 5, y: 6, width: 10, height: 10),
            captureContentRect: .init(x: 0, y: 0, width: 10, height: 10), nativeScale: 2, pixelWidth: 20, pixelHeight: 20)])
    }
    private static func changed(_ kind: String) -> CoreSCKDirectoryFacts {
        let original = facts(), first = original.displays[0]
        switch kind {
        case "bounds": return .init(displays: [.init(id: first.id, bounds: .init(x: -101, y: 0, width: 100, height: 100),
            pixelWidth: 100, pixelHeight: 100), original.displays[1]], windows: original.windows)
        case "pixels": return .init(displays: [.init(id: first.id, bounds: first.bounds, pixelWidth: 200, pixelHeight: 200),
            original.displays[1]], windows: original.windows)
        case "missing": return .init(displays: [first], windows: original.windows)
        case "pid": return .init(displays: original.displays, windows: [.init(id: 77, processID: 123, identityFrame: original.windows[0].identityFrame,
            captureContentRect: original.windows[0].captureContentRect, nativeScale: 2, pixelWidth: 20, pixelHeight: 20)])
        default: return .init(displays: original.displays + [.init(id: 3, bounds: .init(x: 200, y: 0, width: 100, height: 100),
            pixelWidth: 100, pixelHeight: 100)], windows: original.windows)
        }
    }
    private static func image(width: Int, height: Int) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(.init(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }
}

@MainActor private final class CoreSCKPlatformFake: CoreSCKCaptureBackend {
    var granted = true
    var facts: CoreSCKDirectoryFacts
    var images: [CGImage]
    var updates: [Int: CoreSCKDirectoryFacts] = [:]
    var failCapture: Int?
    var cancelCapture: Int?
    private(set) var permissionChecks = 0
    private(set) var readCount = 0
    private(set) var requests: [CoreSCKFrameRequest] = []
    init(facts: CoreSCKDirectoryFacts, images: [CGImage] = []) { self.facts = facts; self.images = images }
    func permissionGranted() -> Bool { permissionChecks += 1; return granted }
    func readSources() async throws -> CoreSCKDirectoryFacts {
        readCount += 1
        if let update = updates[readCount] { facts = update }
        return facts
    }
    func capture(_ request: CoreSCKFrameRequest, limits: CoreCaptureLimits, cancellation: CoreCaptureCancellation) async throws -> CGImage {
        requests.append(request)
        if requests.count == failCapture { throw CoreCaptureError.unavailable }
        guard !images.isEmpty else { throw CoreCaptureError.invalidResult }
        let image = images.removeFirst()
        if requests.count == cancelCapture { cancellation.cancel() }
        return image
    }
}
