import Foundation
import WidgetKit

struct WidgetTodoItem: Identifiable, Hashable {
    var id: UUID
    var title: String
    var isDone: Bool
    var isImportant: Bool
    var isUrgent: Bool
    var dueMinutes: Int?
    var dueTimeText: String? = nil
    var isOverdue: Bool = false
}

struct WidgetRoutineItem: Identifiable, Hashable {
    var id: UUID
    var title: String
    var isDone: Bool
}

struct TodayTasksEntry: TimelineEntry {
    var date: Date
    var todos: [WidgetTodoItem]
    var routines: [WidgetRoutineItem]
    var completedCount: Int
    var totalCount: Int
    var streakCount: Int
    var activeTab: String = "todos"
    var isDebug: Bool = false
    var isPlaceholder: Bool = false

    static var empty: TodayTasksEntry {
        TodayTasksEntry(
            date: Date(),
            todos: [],
            routines: [],
            completedCount: 0,
            totalCount: 0,
            streakCount: 0,
            activeTab: "todos",
            isDebug: false,
            isPlaceholder: false
        )
    }

    static var placeholder: TodayTasksEntry {
        TodayTasksEntry(
            date: Date(),
            todos: [
                WidgetTodoItem(id: UUID(), title: "整理今日工作要点", isDone: true, isImportant: true,
                    isUrgent: false, dueMinutes: 600, dueTimeText: "10:00", isOverdue: false),
                WidgetTodoItem(id: UUID(), title: "完成小组件设计评审", isDone: false, isImportant: true,
                    isUrgent: true, dueMinutes: 840, dueTimeText: "14:00", isOverdue: false),
                WidgetTodoItem(id: UUID(), title: "阅读技术文档 30 分钟", isDone: false, isImportant: false,
                    isUrgent: false, dueMinutes: nil, dueTimeText: nil, isOverdue: false)
            ],
            routines: [
                WidgetRoutineItem(id: UUID(), title: "晨间阅读与思考", isDone: true),
                WidgetRoutineItem(id: UUID(), title: "运动 30 分钟", isDone: false)
            ],
            completedCount: 2,
            totalCount: 5,
            streakCount: 7,
            activeTab: "todos",
            isDebug: false,
            isPlaceholder: true
        )
    }
}

struct TodayTasksTimelineProvider: AppIntentTimelineProvider {
    typealias Entry = TodayTasksEntry
    typealias Intent = TodayTasksConfigurationIntent

    func placeholder(in context: Context) -> TodayTasksEntry {
        TodayTasksEntry.placeholder
    }

    func snapshot(for configuration: TodayTasksConfigurationIntent, in context: Context) async -> TodayTasksEntry {
        let isDebug = configuration.environment == .debug
        return fetchCurrentEntry(isDebug: isDebug)
    }

    func timeline(for configuration: TodayTasksConfigurationIntent, in context: Context) async -> Timeline<TodayTasksEntry> {
        let isDebug = configuration.environment == .debug
        let entry = fetchCurrentEntry(isDebug: isDebug)
        return Timeline(entries: [entry], policy: .never)
    }

    private func fetchCurrentEntry(isDebug: Bool) -> TodayTasksEntry {
        var entry = TodayTasksEntry.empty
        entry.isDebug = isDebug
        return entry
    }
}
