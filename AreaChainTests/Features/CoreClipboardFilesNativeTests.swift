import AppKit
import ApplicationCore
import CoreContracts
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreClipboardFilesNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func orderedBatchAndUnverifiedRecoveryRemainReadableOnTheOriginalPage(language: String, scheme: ColorScheme) async throws {
        let f = try FilesSessionFixture(); defer { f.close() }
        let first = try f.base.file("B first 中文.txt", Data([1])), second = try f.base.file("A empty.bin", Data())
        try await f.observe([first, second])
        let observation = try #require(f.files.observations.first?.input.observation)
        try f.files.retain(observation); await f.files.work?.value
        try f.files.reload(); await f.files.work?.value
        #expect(f.files.verified.isEmpty)
        for minimum in [false, true] {
            let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
            let host = try CoreTaskNativeHost(data: f.base.task, language: language, scheme: scheme, size: size, workspace: f.workspace)
            defer { host.close() }; try await SystemPageHost.settle(host.window)
            let strings = try host.strings(identifier: "clipboard.files.panel")
            #expect(strings.contains("B first 中文.txt") && strings.contains("A empty.bin"))
            #expect(strings.contains(L10n.string("clipboard.files.scope", locale: host.locale)))
            let nodes = SettingsButtonTestSupport.elements(host.window.contentView)
            for id in ["clipboard.file-resolve", "clipboard.file-retry", "clipboard.file-open", "clipboard.cancel-files"] {
                let button = try #require(nodes.first { SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id })
                let frame = try SettingsButtonTestSupport.frame(button, in: host.window)
                #expect(frame.width > 0 && frame.minX >= -1 && frame.maxX <= host.window.contentLayoutRect.width + 1)
                if ["clipboard.file-open", "clipboard.cancel-files"].contains(id) {
                    #expect((button.value(forKey: "accessibilityEnabled") as? NSNumber)?.boolValue == false)
                }
            }
            let list = try #require(nodes.first { SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == "clipboard.file-batches" })
            try await SettingsButtonTestSupport.reveal(list, in: host.window)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("files-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("files-zh-dark-minimum") }
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreClipboardFilesNativeInputTests {
    @Test func originalPageButtonsImportSampleAndVerifiedOpenReadsTheFixedManagedVersion() async throws {
        let f = try FilesSessionFixture(); defer { f.close() }
        let host = try CoreTaskNativeHost(data: f.base.task, language: "en", workspace: f.workspace)
        defer { host.close() }; try await NativeSyntaxUI.prepareFocus(in: host.window)
        func button(_ id: String) throws -> NSObject {
            try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
                SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
            })
        }
        let sample = try button("clipboard.sample-files")
        try await SettingsButtonTestSupport.reveal(sample, in: host.window)
        try await SettingsButtonTestSupport.click(sample, in: host.window); await f.files.work?.value
        #expect(f.files.observations.first?.input.members.count == 3)
        let retain = try button("clipboard.import-files")
        try await SettingsButtonTestSupport.reveal(retain, in: host.window)
        try await SettingsButtonTestSupport.click(retain, in: host.window); await f.files.work?.value
        let row = try #require(f.files.rows.first)
        #expect(row.items.count == 3 && row.items.allSatisfy { $0.outcome != nil })
        #expect(try f.base.task.store.listResources(limit: 10).items.count == 3)
        let open = try button("clipboard.file-open")
        #expect((open.value(forKey: "accessibilityEnabled") as? NSNumber)?.boolValue == true)
        try await SettingsButtonTestSupport.reveal(open, in: host.window)
        try await SettingsButtonTestSupport.click(open, in: host.window); await f.workspace.resourcePreviewWork?.value
        let preview = try #require(f.workspace.resourcePreview)
        #expect(row.input.members.contains { .fixed($0.resource.content.reference) == preview.reference })
        let read = try #require(preview.read)
        #expect(ContentReference.fixed(read.content.reference) == preview.reference)
        try host.attachPNG("files-button-fixed-preview")
    }
}

extension CoreClipboardFilesNativeInputTests {
    @Test func stopReadingButtonRemainsUsableWhileFileHashingIsInProgress() async throws {
        let barrier = FilesObservationBarrier(blocked: false); defer { barrier.release() }
        let f = try FilesSessionFixture(checkpoint: { _ in try barrier.checkpoint() }); defer { f.close() }
        let retained = try f.base.file("retained.txt", Data([9])); try await f.observe([retained])
        let original = f.files.observations.map(\.input); barrier.arm()
        let file = try f.base.file("cancel-native.txt", Data([1, 2, 3])), item = NSPasteboardItem()
        item.setData(Data(file.absoluteString.utf8), forType: .fileURL)
        f.board.clearContents(); try #require(f.board.writeObjects([item]))
        let host = try CoreTaskNativeHost(data: f.base.task, language: "zh-Hans", workspace: f.workspace)
        defer { host.close() }; try await NativeSyntaxUI.prepareFocus(in: host.window)
        func button(_ id: String) throws -> NSObject {
            try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
                SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == id
            })
        }
        let observe = try button("clipboard.observe-files")
        try await SettingsButtonTestSupport.reveal(observe, in: host.window)
        try await SettingsButtonTestSupport.click(observe, in: host.window)
        for _ in 0..<1000 { if barrier.entered { break }; try await Task.sleep(for: .milliseconds(2)) }
        try #require(barrier.entered)
        let cancel = try button("clipboard.cancel-files")
        #expect((cancel.value(forKey: "accessibilityEnabled") as? NSNumber)?.boolValue == true)
        #expect((try button("clipboard.sample-files").value(forKey: "accessibilityEnabled") as? NSNumber)?.boolValue == false)
        try await SettingsButtonTestSupport.reveal(cancel, in: host.window)
        try await SettingsButtonTestSupport.click(cancel, in: host.window); barrier.release(); await f.files.work?.value
        #expect(f.files.canClose && f.files.observations.map(\.input) == original && f.files.rows.isEmpty)
        #expect(try f.base.task.store.listFileImportBatches(limit: 10).items.isEmpty)
    }
}
