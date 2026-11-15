import AppKit
import ApplicationCore
import Foundation
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreResourceDeliveryNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func deliveryAndExplicitJPEGFieldsStayInTheExistingPreviewAtBothWindowSizes(language: String, scheme: ColorScheme) async throws {
        let data = try await makeDeliveryNativeData(); defer { data.close() }
        for minimum in [false, true] {
            let host = try CoreTaskNativeHost(data: data.fixture.task, language: language, scheme: scheme,
                size: minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize, workspace: data.workspace)
            defer { host.close() }
            try await SystemPageHost.settle(host.window)
            let buttons = try host.strings(role: "AXButton")
            for operation in ["copyOriginal", "exportOriginal", "copyReference", "copyResult", "exportResult"] {
                #expect(buttons.contains(L10n.string(String.LocalizationValue("image.delivery.action." + operation), locale: host.locale)))
            }
            let panel = try host.strings(identifier: "image.delivery.panel")
            #expect(panel.contains(L10n.string("image.delivery.scope", locale: host.locale)))
            let fields = SettingsButtonTestSupport.elements(host.window.contentView).compactMap { $0 as? DaybookAppKitTextField }
            #expect(fields.contains { $0.stringValue == "0.75" } && fields.contains { $0.stringValue == "255,255,255" })
            try SystemPageHost.assertContained(["syntax.workspace.header.bounds", "syntax.workspace.search.bounds",
                                                "syntax.workspace.actions.bounds"], in: host.window)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("delivery-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("delivery-zh-dark-minimum") }
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreResourceDeliveryNativeInputTests {
    @Test func originalReferenceAndRenderedButtonsUseTheRegisteredDeliveryAndRespectJPEGToPNGSwitching() async throws {
        let data = try await makeDeliveryNativeData(); defer { data.close() }
        let host = try CoreTaskNativeHost(data: data.fixture.task, workspace: data.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window); try await SystemPageHost.settle(host.window)
        let draft = try #require(data.images.activeDraft), fixed = draft.source
        try press("image.delivery.copyOriginal", host); await data.delivery.work?.value
        let original = try data.fixture.task.store.openResource(.fixed(fixed))
        #expect(data.board.data(forType: .png) == original.bytes)
        try press("image.delivery.copyReference", host); await data.delivery.work?.value
        #expect(data.board.string(forType: .string) == CoreResourceDeliverySession.referenceText(fixed))
        try press("image.delivery.copyResult", host); await data.delivery.work?.value
        #expect(data.board.data(forType: .init("public.jpeg"))?.starts(with: [0xff, 0xd8]) == true)
        let fields = SettingsButtonTestSupport.elements(host.window.contentView).compactMap { $0 as? DaybookAppKitTextField }
        let format = try #require(fields.first { $0.stringValue == "jpeg" })
        try await SettingsButtonTestSupport.reveal(format, in: host.window)
        try #require(host.window.makeFirstResponder(format))
        let editor = try #require(format.currentEditor() as? NSTextView)
        editor.selectAll(nil); editor.insertText("png", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
        #expect(draft.field(.format) == "png" && draft.field(.jpegQuality) == "0.75" && draft.field(.jpegBackground) == "255,255,255")
        try press("image.delivery.exportResult", host); await data.delivery.work?.value
        let png = try Data(contentsOf: data.files.root.appendingPathComponent("native-result.png"))
        #expect(png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
        #expect(try data.fixture.task.store.openResource(.current(fixed.object)).content.reference == fixed)
        #expect(try data.fixture.task.store.listImageEdits(limit: 10, after: nil).items.isEmpty)
        #expect(data.delivery.items.count == 4 && data.delivery.items.allSatisfy { $0.status == .delivered })
        _ = await data.images.flushDrafts()
    }
    private func press(_ identifier: String, _ host: CoreTaskNativeHost) throws {
        let node = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == identifier
        })
        let selector = NSSelectorFromString("accessibilityPerformPress")
        try #require(node.responds(to: selector)); _ = node.perform(selector)
    }
}

@MainActor private func makeDeliveryNativeData() async throws -> DeliveryWorkspaceFixture {
    let data = try DeliveryWorkspaceFixture()
    let original = try await data.fixture.importFile(data.fixture.file("native-original.png", data.fixture.image()), name: "Delivery / 图片交付")
    data.install(); try data.images.open(original.content.reference); await data.images.work?.value
    await data.workspace.resourcePreviewWork?.value
    let draft = try #require(data.images.activeDraft)
    draft.setField(.format, "jpeg"); draft.setField(.jpegQuality, "0.75"); draft.setField(.jpegBackground, "255,255,255")
    draft.setField(.copyName, "native-result.png")
    let flushed = await data.images.flushDrafts(); try #require(flushed)
    return data
}
