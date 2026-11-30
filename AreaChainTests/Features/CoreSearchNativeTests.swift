import AppKit
import ApplicationCore
import CoreContracts
import Domain
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreSearchNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func realWorkspaceShowsLibraryResultsAndMetadataOnlyPreview(language: String, scheme: ColorScheme) async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        _ = try f.seedRecord("needle record", body: "Own needle paragraph", table: "Own needle cell")
        let object = ObjectRef(library: f.task.library, object: .fresh())
        let definition = try TaskDefinition(reference: .init(object: object, revision: .fresh()), title: "needle no body", kind: .oneTime)
        try f.task.store.createTask(definition, occurrence: TaskOccurrence(definition: definition, id: .fresh(), revision: .fresh()))
        f.workspace.navigation.selectedTab = .diary
        f.task.session.commandDraft = "needle"
        try await f.settle()
        for minimum in [false, true] {
            let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
            let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: scheme, size: size, workspace: f.workspace)
            defer { host.close() }
            try await f.settle(); try await SystemPageHost.settle(host.window)
            #expect(f.search.items.count == 2)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("core-search-observed-layout") }
            let title = try host.strings(identifier: "workspace.header.title")
            #expect(title.contains(L10n.string("workspace.search.title", locale: host.locale)))
            #expect(host.fields.contains { $0.placeholderString == L10n.string("content.search.currentList", locale: host.locale) })
            #expect(try host.strings(identifier: "content.search.feedback").contains(L10n.string("content.search.results", locale: host.locale)))
            try SystemPageHost.assertContained(["syntax.workspace.header.bounds", "syntax.workspace.search.bounds",
                                               "syntax.workspace.actions.bounds", "content.search.feedback"], in: host.window)
            if language == "en", scheme == .light, !minimum { try host.attachPNG("core-search-en-light-normal") }
            if language == "zh-Hans", scheme == .dark, minimum { try host.attachPNG("core-search-zh-dark-minimum") }
            await f.search.open(object, location: .title, from: f.search.source)?.value
            try await SystemPageHost.settle(host.window)
            #expect(f.workspace.preview == nil && f.workspace.metadataPreview?.object.object == object)
            #expect(!NativeSyntaxUI.identifiers(in: host.window).contains("content.structured.editor"))
            #expect(try host.strings(identifier: "content.search.noBody").contains(L10n.string("content.search.noBody", locale: host.locale)))
            f.workspace.invokePreviewClose()
            try await SystemPageHost.settle(host.window)
            #expect(!f.workspace.hasPreview && f.search.isPresented)
        }
    }
}

@Suite(.serialized) @MainActor
struct CoreSearchNativeInputTests {
    @Test(arguments: ["en", "zh-Hans"])
    func nativeFilterControlsApplyATypeAndExistingTagWithoutChangingTagPageRange(language: String) async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let record = try f.seedRecord("Selected", body: "Body")
        _ = try f.seedTask("Unselected")
        let object = record.metadata.reference.object
        _ = try CoreSearchFixture.tag("Shared tag", kind: .record, object: object, in: f.task.store)
        let tags = try #require(f.workspace.tags)
        try tags.list(recycled: true)
        let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: f.workspace)
        defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await pressSearchFilter("content.search.filters.open", in: host)
        try await pressSearchFilter("content.search.filter.type.record", in: host,
            title: L10n.string("core.trash.kind.record", locale: host.locale))
        try await pressSearchFilter("content.search.filter.tag", in: host, title: "Shared tag")
        try await pressSearchFilter("content.search.filters.apply", in: host,
            title: L10n.string("content.search.filters.apply", locale: host.locale))
        try await f.settle()
        #expect(tags.showsRecycled && tags.current == nil)
        #expect(f.search.items.map(\.object.object) == [object] && f.search.items.first?.locations == [.object])
        let source = language == "en" ? "/search query --types task" : "/搜索 查询 --types task"
        try await submitPipeline(source, in: host)
        try await f.settle()
        #expect(f.search.query?.types == [.task] && f.search.query?.directTags.isEmpty == true)
    }

    private func pressSearchFilter(_ identifier: String, in host: CoreTaskNativeHost, title: String? = nil) async throws {
        try await SystemPageHost.settle(host.window)
        let windows = [host.window] + NSApp.windows.filter { $0 !== host.window && $0.isVisible }
        let node = try #require(windows.lazy.flatMap { SettingsButtonTestSupport.elements($0.contentView) }.first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == identifier
        })
        if let title {
            let label = SettingsButtonTestSupport.value(node, "accessibilityLabel") as? String
            let name = SettingsButtonTestSupport.value(node, "accessibilityTitle") as? String
            #expect(label == title || name == title)
        }
        let action = NSSelectorFromString("accessibilityPerformPress")
        try #require(node.responds(to: action))
        _ = node.perform(action)
        try await SystemPageHost.settle(host.window)
    }

    @Test(arguments: ["en", "zh-Hans"])
    func filteredPipelineUsesTheSameNativeInputAndCompletesOnlyTheTaggedTask(language: String) async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let target = try f.seedTask("准备讲稿已选"), other = try f.seedTask("准备讲稿未选")
        let first = try f.seedPipelineTag("Scope", for: target), second = try f.seedPipelineTag("Ready", for: target)
        let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: f.workspace)
        defer { host.close() }
        let source = language == "en" ? #"/search query "准备讲稿" --types task --tags Scope,Ready | search tasks | task complete"#
            : #"/搜索 查询 "准备讲稿" --types task --tags Scope,Ready | 搜索 筛选事项 | 事项 完成"#
        try await submitPipeline(source, in: host)
        await f.workspace.pipeline.work?.value
        try await SystemPageHost.settle(host.window)
        let run = try #require(f.workspace.pipeline.journal?.selected)
        #expect(run.intent.tagBindings == [first.reference.object, second.reference.object])
        #expect(run.tasks?.map(\.object) == [target.definition.reference] && run.phase == .completed)
        #expect(try f.task.store.readTask(target.occurrence.reference)?.occurrence.state == .completed)
        #expect(try f.task.store.readTask(other.occurrence.reference)?.occurrence == other.occurrence)
        #expect(f.task.session.commandDraft.isEmpty && f.port.recordedRequests.isEmpty)
        let feedback = try host.strings(identifier: "core.tasks.feedback")
        #expect(feedback.contains(L10n.string("core.pipeline.completed", locale: host.locale)))
    }

    @Test(arguments: ["en", "zh-Hans"])
    func pipelineRunsViaNativeReturnAndReportsItsFinalEffect(language: String) async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        let item = try f.seedTask("准备讲稿"), record = try f.seedRecord("准备讲稿记录", body: "original")
        let host = try CoreTaskNativeHost(data: f.task, language: language, scheme: language == "en" ? .light : .dark,
            size: language == "en" ? DaybookMetrics.Window.workspaceSize : DaybookMetrics.Window.workspaceMinSize, workspace: f.workspace)
        defer { host.close() }
        let source = language == "en" ? #"/search query "准备讲稿" | search tasks | task complete"#
            : #"/搜索 查询 "准备讲稿" | 搜索 筛选事项 | 事项 完成"#
        let barrier = f.port.holdSearch("准备讲稿")
        defer { barrier.release() }
        try await submitPipeline(source, in: host)
        try await barrier.wait()
        try await SystemPageHost.settle(host.window)
        #expect(f.workspace.pipeline.phase == .running && f.task.session.commandDraft == source)
        #expect(NativeSyntaxUI.identifiers(in: host.window).contains("pipeline.cancel"))
        barrier.release()
        await f.workspace.pipeline.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(f.workspace.pipeline.phase == .completed && f.workspace.pipeline.completedSteps == 3)
        #expect(f.task.session.commandDraft.isEmpty && f.task.port.requests.isEmpty
            && f.workspace.pipeline.journal?.selected?.prepared?.mutation.target == item.occurrence.reference)
        let completed = try f.task.store.readTask(item.occurrence.reference)
        let preserved = try f.task.store.readRecord(record.metadata.reference.object)
        let feedback = try host.strings(identifier: "core.tasks.feedback")
        #expect(completed?.occurrence.state == .completed && preserved == record)
        #expect(feedback.contains(L10n.string("core.pipeline.completed", locale: host.locale)))
        let list = language == "en" ? "/pipeline runs" : "/管道 运行列表"
        try await submitPipeline(list, in: host)
        await f.workspace.pipeline.work?.value
        try await SystemPageHost.settle(host.window)
        #expect(f.task.session.commandDraft.isEmpty && f.workspace.pipeline.journal?.runs.count == 1)
        #expect(NativeSyntaxUI.identifiers(in: host.window).contains("core.pipeline.panel"))
        let close = language == "en" ? "/pipeline close" : "/管道 关闭列表"
        try await submitPipeline(close, in: host)
        try await SystemPageHost.settle(host.window)
        #expect(f.task.session.commandDraft.isEmpty && f.workspace.pipeline.journal?.isPresented == false)
        #expect(f.port.recordedRequests.count == 1)
    }

    @Test func originalInputShowsPipelineRecoveryButtonsWhichDoNotRepeatTheQuery() async throws {
        let f = try CoreSearchFixture(durablePipeline: false); defer { f.close() }
        let item = try f.seedTask("prepare task")
        f.task.port.behavior = .failBeforeCommit
        let host = try CoreTaskNativeHost(data: f.task, workspace: f.workspace); defer { host.close() }
        let source = #"/search query "prepare" | search tasks | task complete"#
        try await submitPipeline(source, in: host)
        await f.workspace.pipeline.work?.value
        try await SystemPageHost.settle(host.window)
        let pending = try #require(f.task.session.pendingRequest)
        #expect(f.task.session.commandDraft == source && f.workspace.pipeline.phase == .unknown)
        try await clickPipelineControl("pipeline.resolve", in: host)
        #expect(f.workspace.pipeline.messageKey == "core.pipeline.notRecorded" && f.task.port.requests == [pending])
        try await clickPipelineControl("pipeline.retry", in: host)
        let stored = try f.task.store.readTask(item.occurrence.reference)
        #expect(stored?.occurrence.state == .completed && f.workspace.pipeline.phase == .completed)
        #expect(f.port.recordedRequests.count == 1 && f.task.port.requests == [pending, pending] && f.task.session.commandDraft.isEmpty)
    }

    private func submitPipeline(_ source: String, in host: CoreTaskNativeHost) async throws {
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let field = try #require(host.fields.first {
            $0.placeholderString == L10n.string("content.search.currentList", locale: host.locale)
        })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText(source, replacementRange: .init(location: 0, length: editor.string.utf16.count))
        host.window.sendEvent(try host.returnEvent())
    }

    private func clickPipelineControl(_ identifier: String, in host: CoreTaskNativeHost) async throws {
        let node = try #require(SettingsButtonTestSupport.elements(host.window.contentView).first {
            SettingsButtonTestSupport.value($0, "accessibilityIdentifier") as? String == identifier
        })
        try await SettingsButtonTestSupport.reveal(node, in: host.window)
        try await SettingsButtonTestSupport.click(node, in: host.window)
    }

    @Test func nativeHeaderCompositionDoesNotExecuteCommandsAndOrdinaryTextThenUsesTheSameCommandChain() async throws {
        let f = try CoreSearchFixture(); defer { f.close() }
        _ = try f.seedTask("needle task")
        _ = try f.seedRecord("needle record", body: "record body")
        let host = try CoreTaskNativeHost(data: f.task, workspace: f.workspace); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let field = try #require(host.fields.first {
            $0.placeholderString == L10n.string("content.search.currentList", locale: host.locale)
        })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setMarkedText("/task create Unwanted", selectedRange: .init(location: 21, length: 0),
            replacementRange: .init(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        host.window.sendEvent(try host.returnEvent())
        try await SystemPageHost.settle(host.window)
        #expect(try f.task.store.listTasks(limit: 100).items.count == 1)
        editor.unmarkText()
        editor.insertText("needle", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await f.settle(); try await SystemPageHost.settle(host.window)
        #expect(f.search.items.count == 2 && f.task.session.commandDraft == "needle")
        #expect(host.window.firstResponder === editor)
        editor.insertText("/record create \"Native command body\" --title \"Native search record\"",
            replacementRange: .init(location: 0, length: editor.string.utf16.count))
        host.window.sendEvent(try host.returnEvent())
        try await SystemPageHost.settle(host.window)
        #expect(try f.task.store.readRecordTarget(.name("Native search record")).metadata.title == "Native search record")
        #expect(try f.task.store.listRecords(limit: 100).items.count == 2)
        #expect(f.task.session.commandDraft.isEmpty)
        #expect(f.port.mainThreadReads == 0)
    }
}
