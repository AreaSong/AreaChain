import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreTaskNativeRenderingTests {
    @Test(arguments: ["en", "zh-Hans"], [ColorScheme.light, .dark])
    func sameWorkspaceRendersLanguagesThemesAndBothSizes(language: String, scheme: ColorScheme) async throws {
        let data = try CoreTaskSessionFixture(); defer { data.close() }
        let item = try data.seed("合成事项 / Synthetic task with a longer title")
        data.session.beginEditing(item)
        let draft = try #require(data.session.activeEditDraft)
        draft.body = "合成正文用于本机界面验收。\nSynthetic description for native layout verification."
        for minimum in [false, true] {
            let size = minimum ? DaybookMetrics.Window.workspaceMinSize : DaybookMetrics.Window.workspaceSize
            let host = try CoreTaskNativeHost(data: data, language: language, scheme: scheme, size: size)
            defer { host.close() }
            try await SystemPageHost.settle(host.window)
            let view = try #require(host.window.contentView)
            #expect(view.bounds.width <= size.width + 1 && view.bounds.height <= size.height + 1)
            let fields = host.fields
            #expect(fields.contains { $0.placeholderString == L10n.string("core.tasks.search", locale: host.locale) })
            #expect(fields.filter { $0.placeholderString == L10n.string("core.tasks.title", locale: host.locale) }.count == 2)
            let title = try host.strings(identifier: "workspace.header.title")
            let buttons = try host.strings(role: "AXButton")
            #expect(title.contains(L10n.string("tab.allItems", locale: host.locale)))
            #expect(buttons.contains(L10n.string("core.tasks.save", locale: host.locale)))
            #expect(buttons.contains(L10n.string("content.draft.discard", locale: host.locale)))
            try SystemPageHost.assertContained(["syntax.workspace.header.bounds", "syntax.workspace.search.bounds",
                                               "syntax.workspace.actions.bounds", "core.tasks.feedback"], in: host.window)
            let header = try NativeSyntaxUI.frame("syntax.workspace.header.bounds", in: host.window)
            let search = try NativeSyntaxUI.frame("syntax.workspace.search.bounds", in: host.window)
            let actions = try NativeSyntaxUI.frame("syntax.workspace.actions.bounds", in: host.window)
            #expect(abs(search.midX - header.midX) < 1)
            #expect(!search.intersects(actions))
            for field in fields {
                let frame = field.convert(field.bounds, to: view)
                #expect(frame.minX >= -1 && frame.maxX <= view.bounds.maxX + 1)
                #expect(frame.minY >= -1 && frame.maxY <= view.bounds.maxY + 1)
            }
            #expect(host.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (scheme == .dark ? .darkAqua : .aqua))
            if language == "en" && scheme == .light && !minimum {
                try host.attachPNG("core-task-native-en-light-normal")
            }
            if language == "zh-Hans" && scheme == .dark && minimum {
                try host.attachPNG("core-task-native-zh-dark-minimum")
            }
        }
        #expect(data.session.activeEditDraft === draft)
        #expect(draft.body.contains("合成正文"))
    }
}

@Suite(.serialized) @MainActor
struct CoreTaskNativeInputTests {
    @Test func realTaskTitleReturnDoesNotSubmitMarkedTextThenSavesOnce() async throws {
        let data = try CoreTaskSessionFixture(); defer { data.close() }
        let host = try CoreTaskNativeHost(data: data); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let field = try #require(host.fields.first {
            $0.placeholderString == L10n.string("core.tasks.title", locale: host.locale)
        })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setMarkedText("组", selectedRange: .init(location: 1, length: 0),
                             replacementRange: .init(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        host.window.sendEvent(try host.returnEvent())
        try await SystemPageHost.settle(host.window)
        #expect(data.session.items.isEmpty)
        editor.unmarkText()
        editor.insertText("组合事项", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
        #expect(data.session.createTitle == "组合事项")
        host.window.sendEvent(try host.returnEvent())
        try await SystemPageHost.settle(host.window)
        #expect(data.session.items.count == 1)
        #expect(data.session.items.first?.definition.title == "组合事项")
        #expect(data.session.createTitle.isEmpty)
    }

    @Test func realTaskBodyCommandReturnProtectsCompositionAndKeepsNativeUndo() async throws {
        let data = try CoreTaskSessionFixture(); defer { data.close() }
        data.session.createTitle = "正文组合事项"
        let host = try CoreTaskNativeHost(data: data); defer { host.close() }
        try await NativeSyntaxUI.prepareFocus(in: host.window)
        try await SystemPageHost.settle(host.window)
        let editor = try #require(host.editors.first)
        try #require(host.window.makeFirstResponder(editor))
        editor.insertText("先前正文", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
        let beforeComposition = editor.string
        #expect(beforeComposition == "先前正文")
        #expect(data.session.createBody == beforeComposition)
        editor.setMarkedText("组合", selectedRange: .init(location: 2, length: 0),
                             replacementRange: .init(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        #expect(host.window.performKeyEquivalent(with: try host.returnEvent(command: true)))
        try await SystemPageHost.settle(host.window)
        #expect(data.session.items.isEmpty)
        #expect(editor.hasMarkedText())
        editor.unmarkText()
        try await SystemPageHost.settle(host.window)
        let beforeReplacement = editor.string
        #expect(!beforeReplacement.utf8.elementsEqual(beforeComposition.utf8))
        #expect(Array(data.session.createBody.utf8) == Array(beforeReplacement.utf8))
        let undo = try #require(editor.undoManager)
        // 组合态保护已独立断言；另以一次明确插入验证撤销，不承诺整个 IME 事务的自动分组粒度。
        undo.removeAllActions()
        editor.breakUndoCoalescing()
        try #require(!undo.canUndo)
        editor.insertText("组合后的正文", replacementRange: .init(location: 0, length: editor.string.utf16.count))
        try await SystemPageHost.settle(host.window)
        #expect(data.session.createBody == "组合后的正文")
        #expect(undo.canUndo)
        undo.undo()
        try await SystemPageHost.settle(host.window)
        #expect(data.session.items.isEmpty)
        #expect(Array(editor.string.utf8) == Array(beforeReplacement.utf8))
        #expect(Array(data.session.createBody.utf8) == Array(beforeReplacement.utf8))
        undo.redo()
        try await SystemPageHost.settle(host.window)
        #expect(editor.string == "组合后的正文")
        #expect(data.session.createBody == "组合后的正文")
        #expect(host.window.performKeyEquivalent(with: try host.returnEvent(command: true)))
        try await SystemPageHost.settle(host.window)
        #expect(data.session.items.count == 1)
        let item = try #require(data.session.items.first)
        #expect(CoreTaskEditDraft.text(item) == "组合后的正文")
        #expect(data.session.createBody.isEmpty)
    }
}

@MainActor final class CoreTaskNativeHost {
    let window: NSWindow
    let locale: Locale

    init(data: CoreTaskSessionFixture, language: String = "zh-Hans", scheme: ColorScheme = .light,
         size: NSSize = DaybookMetrics.Window.workspaceSize, workspace: CoreWorkspaceSession? = nil, resizable: Bool = false,
         suppliedWindow: NSWindow? = nil) throws {
        locale = Locale(identifier: language)
        let navigation = workspace?.navigation ?? WorkspaceNavigation(boardSelection: BoardSelection())
        if workspace == nil { navigation.selectedTab = .allItems }
        let container = try AppStartup.memoryContainer()
        let preferences = AppPreferences(defaults: try #require(UserDefaults(suiteName: "AreaChain.CoreTaskNative." + UUID().uuidString)))
        preferences.language = language == "en" ? .english : .chinese
        window = SystemPageHost.window(MainSplitWorkspaceView(isolatedCore: navigation, tasks: data.session, workspace: workspace),
            container: container, scheme: scheme, locale: language, size: size, prefs: preferences,
            suppliedWindow: suppliedWindow, resizable: resizable)
    }

    var fields: [DaybookAppKitTextField] {
        views(window.contentView).compactMap { $0 as? DaybookAppKitTextField }.filter {
            !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
        }
    }

    var editors: [DaybookAppKitTextView] {
        views(window.contentView).compactMap { $0 as? DaybookAppKitTextView }.filter { !$0.isFieldEditor && $0.isEditable }
    }

    func returnEvent(command: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? .command : [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    }

    func attachPNG(_ name: String) throws {
        let view = try #require(window.contentView)
        window.displayIfNeeded(); view.displayIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        Attachment.record(png, named: name + ".png")
    }

    /// 只检查当前宿主的标题子树或按钮角色，正文恰好包含同名文字不能冒充界面标签。
    func strings(identifier: String? = nil, role: String? = nil) throws -> String {
        let view = try #require(window.contentView)
        let all = accessibleNodes(view)
        let scoped: [NSObject]
        if let identifier {
            let root = try #require(all.first { string($0, "accessibilityIdentifier") == identifier }, "缺少AX子树：\(identifier)")
            scoped = accessibleNodes(root)
        } else { scoped = all }
        return scoped.filter { role == nil || string($0, "accessibilityRole") == role }.flatMap { element in
            ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap { string(element, $0) }
        }.joined(separator: "\n")
    }

    private func accessibleNodes(_ root: NSObject) -> [NSObject] {
        var queue = [root], result: [NSObject] = [], visited: Set<ObjectIdentifier> = []
        while let element = queue.popLast() {
            guard visited.insert(ObjectIdentifier(element)).inserted else { continue }
            result.append(element)
            if let view = element as? NSView { queue.append(contentsOf: view.subviews) }
            let selector = NSSelectorFromString("accessibilityChildren")
            if element.responds(to: selector), let children = element.perform(selector)?.takeUnretainedValue() as? [Any] {
                queue.append(contentsOf: children.compactMap { $0 as? NSObject })
            }
        }
        return result
    }

    private func string(_ element: NSObject, _ name: String) -> String? {
        let selector = NSSelectorFromString(name)
        guard element.responds(to: selector) else { return nil }
        return element.perform(selector)?.takeUnretainedValue() as? String
    }

    func close() { SystemPageHost.release(window) }

    private func views(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { views($0) }
    }
}
