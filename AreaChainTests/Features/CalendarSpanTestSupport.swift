import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import AreaChain

/// 直接挂载生产日历；仅观察页头 preference，不镜像或注入 span、draft、keyboardFocus。
@MainActor
final class CalendarSpanTestSupport {
    typealias Native = SettingsButtonTestSupport
    let fixture: Native
    let window: NSWindow
    let locale: String
    let embedded: Bool
    let todos: [TodoItem]
    let originalTodos: [TodoSnapshot]
    let probe = CalendarHeaderProbe()
    let restore: () -> Void
    private var saveObserver: NSObjectProtocol?
    /// 嵌入页头只有统一搜索；经唯一装配挂接导航为 `.shared` 的工作台控制器（页面仍按无宿主运行）。
    private var search: (UnifiedSearchProductionFixture, UnifiedSearchProductionAssembly)?
    private(set) var saves = 0
    var context: ModelContext { fixture.container.mainContext }
    var selectedKey: String { BoardSelection.shared.inspectingDayKey }

    init(width: CGFloat = 1000, locale: String = "en", scheme: ColorScheme = .light,
         embedded: Bool = false, day: String = "2026-09-30", height: CGFloat = 760) throws {
        fixture = try Native()
        self.locale = locale
        self.embedded = embedded
        restore = Self.preserveState()
        WorkspaceNavigation.shared.revealTab(.calendar)
        WorkspaceNavigation.shared.searchPresentation = nil
        BoardSelection.shared.inspectingDayKey = day
        let tag = TagItem(name: "QA", sortOrder: 0)
        fixture.container.mainContext.insert(tag)
        todos = [
            TodoItem(title: "Synthetic selected first", dayKey: day),
            TodoItem(title: "Synthetic selected second", dayKey: day),
            TodoItem(title: "Synthetic adjacent", dayKey: DayKey.shifted(day, by: 1)),
            TodoItem(title: "Synthetic outside week", dayKey: DayKey.shifted(day, by: 14))
        ]
        for todo in todos {
            todo.tagIDs = tag.id.uuidString
            fixture.container.mainContext.insert(todo)
        }
        try fixture.container.mainContext.save()
        originalTodos = todos.map(\.snapshot)
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        var assembled: (UnifiedSearchProductionFixture, UnifiedSearchProductionAssembly)?
        if embedded {
            let searchFixture = try UnifiedSearchProductionFixture(container: fixture.container, navigation: .shared)
            let assembly = try searchFixture.assembly()
            // 控制器默认 inputFocused 为真，挂载时会抢走日历清单的焦点；这些用例考察页面键盘，搜索框只在用例显式聚焦时取焦点。
            assembly.workspace.inputFocused = false
            assembled = (searchFixture, assembly)
        }
        search = assembled
        let root = CalendarSpanHost(page: CalendarPage(todayKey: day, routines: [], checks: [], todos: todos),
                                    probe: probe, embedded: embedded, width: width, search: assembled?.1.workspace)
            .environment(\.calendar, calendar)
        window = SystemPageHost.window(root, container: fixture.container, scheme: scheme, locale: locale,
                                       size: NSSize(width: width, height: height), embedded: embedded, prefs: fixture.prefs)
        saveObserver = NotificationCenter.default.addObserver(forName: ModelContext.willSave,
            object: context, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saves += 1 }
            }
    }

    func close() {
        SystemPageHost.release(window)
        if let search { search.1.discard(); search.0.cleanup() }
        if let saveObserver { NotificationCenter.default.removeObserver(saveObserver) }
        restore()
        fixture.cleanup()
    }

    func prepare() async throws {
        try await NativeSyntaxUI.prepareFocus(in: window)
        try await SystemPageHost.settle(window)
    }

    func text(_ key: String) -> String { MenuButtonTestSupport.localized(key, locale) }

    /// ViewThatFits 的未采用候选仍可存在于 NSView 树；须同时检查祖先可见性和实际命中。
    func visible(_ node: NSObject) -> Bool {
        guard let rect = try? Native.frame(node, in: window), !rect.isEmpty,
              let content = window.contentView, content.bounds.contains(rect) else { return false }
        if let view = node as? NSView, view.isHiddenOrHasHiddenAncestor { return false }
        var ancestor: NSObject? = node
        var ancestors = Set<ObjectIdentifier>()
        while let current = ancestor, ancestors.insert(ObjectIdentifier(current)).inserted {
            // SwiftUI 按钮没有对应 NSControl。其当前 AX 父链必须抵达可见 hosting view。
            if current === content { return true }
            if let view = current as? NSView, view !== content {
                guard view.window === window, !view.isHiddenOrHasHiddenAncestor else { return false }
                let point = content.convert(NSPoint(x: rect.midX, y: rect.midY), from: nil)
                if let hit = content.hitTest(point), hit === view || hit.isDescendant(of: view) { return true }
            }
            ancestor = Native.value(current, "accessibilityParent") as? NSObject
        }
        let screen = window.convertPoint(toScreen: NSPoint(x: rect.midX, y: rect.midY))
        var hit = content.accessibilityHitTest(screen) as? NSObject
        var visited = Set<ObjectIdentifier>()
        while let current = hit, visited.insert(ObjectIdentifier(current)).inserted {
            if current === node { return true }
            if let frame = try? Native.frame(current, in: window), frame == rect,
               MenuButtonTestSupport.title(current) == MenuButtonTestSupport.title(node) { return true }
            hit = Native.value(current, "accessibilityParent") as? NSObject
        }
        return false
    }

    func nodes() -> [NSObject] { Native.elements(window.contentView).filter(visible) }

    func node(_ key: String) throws -> NSObject {
        let candidates = Native.elements(window.contentView).filter {
            Native.value($0, "accessibilityIdentifier") as? String == key
                || MenuButtonTestSupport.title($0) == text(key)
        }
        let matches = candidates.filter(visible)
        try #require(matches.count == 1, "可见入口必须唯一：\(key)，实际 \(matches.count)")
        return try #require(matches.first)
    }

    func switchSpan(_ span: CalendarSpan) async throws {
        if embedded {
            try await switchHeaderSpan(span)
            return
        }
        let target = try node("calendar.span." + span.rawValue)
        try Native.assertBounds([target], in: window)
        try #require(window.isKeyWindow)
        let rect = try Native.frame(target, in: window)
        let point = NSPoint(x: rect.midX, y: rect.midY)
        // 原生对照的 mouseDown 同步进入追踪循环，释放事件必须预先进入队列。
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(try MenuButtonTestSupport.mouse(type, at: point, in: window), atStart: false)
        }
        try await SystemPageHost.settle(window)
    }

    private func switchHeaderSpan(_ span: CalendarSpan) async throws {
        let spanMenu = try await openHeaderSpanMenu()
        try MenuButtonTestSupport.dispatch(text("calendar.span." + span.rawValue), in: spanMenu)
        try await SystemPageHost.settle(window)
    }

    func openHeaderSpanMenu() async throws -> NSMenu {
        let directKey = "workspace.header.action.calendar.span"
        let overflowKey = "workspace.header.more"
        let offered = nodes().compactMap { Native.value($0, "accessibilityIdentifier") as? String }
            .filter { $0 == directKey || $0 == overflowKey }
        try #require(offered.count == 1, "当前日历须有唯一可见的范围入口，实际 \(offered)")
        let trigger = try #require(offered.first)
        // Escape 仅结束系统菜单追踪；实际范围变化来自取回的生产菜单项，未发送给日历。
        let menu = try await MenuButtonTestSupport.openAndEscape(node(trigger), in: window)
        if trigger == directKey { return menu }
        let titles = Set(CalendarSpan.allCases.map { text("calendar.span." + $0.rawValue) })
        let matches = menu.items.compactMap(\.submenu).filter { titles.isSubset(of: $0.items.map(\.title)) }
        try #require(matches.count == 1)
        return try #require(matches.first)
    }

    func key(_ code: UInt16, chars: String = "") async throws {
        try #require(window.isKeyWindow)
        NSApp.postEvent(try PickerNativeTestSupport.key(code: code, chars: chars, in: window), atStart: false)
        try await SystemPageHost.settle(window)
    }

    func assertSpan(_ span: CalendarSpan) throws {
        let action = try #require(probe.content.actions.first { $0.id == "calendar.span" })
        #expect(action.children.map(\.id) == ["calendar.month", "calendar.week"])
        #expect(action.children.filter(\.isActive).map(\.id) == ["calendar." + span.rawValue])
        guard !embedded else { return }
        for item in CalendarSpan.allCases {
            let target = try node("calendar.span." + item.rawValue)
            if Native.value(target, "accessibilityRole") as? String == "AXRadioButton" {
                #expect((Native.value(target, "accessibilityValue") as? NSNumber)?.boolValue == (item == span))
            } else {
                #expect((target.value(forKey: "accessibilitySelected") as? NSNumber)?.boolValue == (item == span))
            }
        }
    }

    func assertWeekProjection() {
        let identifiers = Set(Native.elements(window.contentView).compactMap {
            Native.value($0, "accessibilityIdentifier") as? String
        }.filter { $0.hasPrefix("calendar.week.20") })
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        #expect(identifiers == Set(DayKey.weekKeys(containing: selectedKey, calendar: calendar).map {
            "calendar.week." + $0
        }))
    }

    func field() throws -> DaybookAppKitTextField {
        try #require(Native.elements(window.contentView).compactMap { $0 as? DaybookAppKitTextField }.first {
            $0.placeholderString == text("calendar.add") && !$0.isHiddenOrHasHiddenAncestor
                && $0.visibleRect.width > 0
        })
    }

    func assertUnchanged() throws {
        #expect(try context.fetchCount(FetchDescriptor<TodoItem>()) == 4)
        #expect(try context.fetchCount(FetchDescriptor<TagItem>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<DiaryEntry>()) == 0)
        #expect(saves == 0)
        #expect(todos.allSatisfy { !$0.isDone && !$0.tagIDs.isEmpty })
        #expect(todos.map(\.snapshot) == originalTodos)
        #expect(!context.hasChanges)
    }

    func enterAndInspect(_ todo: TodoItem) async throws {
        try await key(36, chars: "\r")
        try await key(36, chars: "\r")
        #expect(WorkspaceNavigation.shared.selectedTaskID == todo.id)
        #expect(selectedKey == todo.dayKey)
    }

    /// 只记录真实控件投影和原生状态；业务焦点另由首次按键、列表排序及检查结果证明。
    func recordRoute(_ stage: String) {
        let active = probe.content.actions.first?.children.filter(\.isActive).map(\.id) ?? []
        let inspected = WorkspaceNavigation.shared.selectedTaskID.flatMap { id in todos.firstIndex { $0.id == id } }
        print("Calendar10F \(stage) embedded=\(embedded) span=\(active) day=\(selectedKey) "
            + "textEditor=\(window.firstResponder is NSTextView) windowResponder=\(window.firstResponder is NSWindow) "
            + "inspectedIndex=\(String(describing: inspected)) saves=\(saves)")
    }

    static func preserveState() -> () -> Void {
        let selection = BoardSelection.shared
        let day = selection.inspectingDayKey, diaryDay = selection.diaryDayKey
        let diaryID = selection.inspectingDiaryID, discard = selection.discardEditsOnBlur
        let nav = WorkspaceNavigation.shared
        let listing = MenuButtonTestSupport.preserveListingNavigation()
        let targets = nav.inspectorTargetIDs
        let tab = nav.selectedTab, tag = nav.selectedTagID, inlineTitle = nav.isInlineTitleVisible
        let pending = nav.pendingLaneSession, filter = nav.pendingFilter, trash = nav.focusedTrashID
        let search = nav.searchPresentation
        return {
            nav.selectedTab = tab
            nav.selectedTagID = tag
            nav.isInlineTitleVisible = inlineTitle
            nav.pendingLaneSession = pending
            nav.pendingFilter = filter
            nav.focusedTrashID = trash
            nav.searchPresentation = search
            nav.updateInspectorTargets(targets)
            listing()
            selection.inspectingDayKey = day
            selection.diaryDayKey = diaryDay
            selection.inspectingDiaryID = diaryID
            selection.discardEditsOnBlur = discard
        }
    }
}

@MainActor
final class CalendarHeaderProbe {
    var content = WorkspaceHeaderContent()
}

private struct CalendarSpanHost: View {
    let page: CalendarPage
    let probe: CalendarHeaderProbe
    let embedded: Bool
    let width: CGFloat
    var search: UnifiedSearchController?

    var body: some View {
        page
            .padding(.top, embedded ? WorkspaceHeaderGeometry(width: width).height : 0)
            .overlayPreferenceValue(WorkspaceHeaderContentKey.self, alignment: .top) { content in
                if embedded {
                    WorkspaceHeaderBar(navigation: .shared, tags: [], searchController: search, content: content)
                        .frame(height: WorkspaceHeaderGeometry(width: width).height)
                }
            }
            .unifiedSearchOverlayHost()
            .backgroundPreferenceValue(WorkspaceHeaderContentKey.self) { content in
                observe(content)
            }
    }

    private func observe(_ content: WorkspaceHeaderContent) -> some View {
        probe.content = content
        return Color.clear.frame(width: 0, height: 0)
    }
}
