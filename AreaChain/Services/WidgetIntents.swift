import AppIntents
import Foundation

typealias OrdinaryWorkspaceIntentResult = IntentResultContainer<Never, Never, Never, Never>

/// 系统仍可能向主应用投递安装前保留的小组件操作。保留意图身份，明确返回不可用。
struct ToggleTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "切换待办完成状态"
    static var description = IntentDescription("在小组件中直接标记待办事项为完成或未完成")

    @Parameter(title: "待办 ID")
    var taskId: String

    @Parameter(title: "环境标识")
    var isDebug: Bool

    init() {
        self.taskId = ""
        self.isDebug = false
    }

    init(taskId: String, isDebug: Bool = false) {
        self.taskId = taskId
        self.isDebug = isDebug
    }

    func perform() async throws -> OrdinaryWorkspaceIntentResult {
        throw OrdinaryWorkspaceEntryFailure.unavailable
    }
}

/// 主应用端注册的切换习惯打卡 AppIntent
struct ToggleRoutineIntent: AppIntent {
    static var title: LocalizedStringResource = "切换习惯打卡"
    static var description = IntentDescription("在小组件中直接完成今日习惯打卡")

    @Parameter(title: "习惯 ID")
    var routineId: String

    @Parameter(title: "日期键")
    var dayKey: String

    @Parameter(title: "环境标识")
    var isDebug: Bool

    init() {
        self.routineId = ""
        self.dayKey = ""
        self.isDebug = false
    }

    init(routineId: String, dayKey: String, isDebug: Bool = false) {
        self.routineId = routineId
        self.dayKey = dayKey
        self.isDebug = isDebug
    }

    func perform() async throws -> OrdinaryWorkspaceIntentResult {
        throw OrdinaryWorkspaceEntryFailure.unavailable
    }
}

/// 主应用端注册的手记翻页 AppIntent
struct DiaryPageIntent: AppIntent {
    static var title: LocalizedStringResource = "切换手记翻页"
    static var description = IntentDescription("在手记小组件中原位翻阅今日的多篇手记")

    @Parameter(title: "翻页方向")
    var direction: String

    @Parameter(title: "环境标识")
    var isDebug: Bool

    init() {
        self.direction = "next"
        self.isDebug = false
    }

    init(direction: String, isDebug: Bool = false) {
        self.direction = direction
        self.isDebug = isDebug
    }

    func perform() async throws -> OrdinaryWorkspaceIntentResult {
        throw OrdinaryWorkspaceEntryFailure.unavailable
    }
}

/// 主应用端注册的手记微打卡 AppIntent
struct DiaryQuickMoodIntent: AppIntent {
    static var title: LocalizedStringResource = "一键记录微状态"
    static var description = IntentDescription("在手记小组件中一键追加当前微状态与心情")

    @Parameter(title: "状态文案")
    var moodText: String

    @Parameter(title: "环境标识")
    var isDebug: Bool

    init() {
        self.moodText = "☕️ 摸鱼"
        self.isDebug = false
    }

    init(moodText: String, isDebug: Bool = false) {
        self.moodText = moodText
        self.isDebug = isDebug
    }

    func perform() async throws -> OrdinaryWorkspaceIntentResult {
        throw OrdinaryWorkspaceEntryFailure.unavailable
    }
}

/// 主应用端注册的事项分类切换 AppIntent
struct TasksTabIntent: AppIntent {
    static var title: LocalizedStringResource = "切换事项分类"
    static var description = IntentDescription("在今日小组件中原位切换显示待办或习惯")

    @Parameter(title: "分类标识")
    var tab: String

    @Parameter(title: "环境标识")
    var isDebug: Bool

    init() {
        self.tab = "todos"
        self.isDebug = false
    }

    init(tab: String, isDebug: Bool = false) {
        self.tab = tab
        self.isDebug = isDebug
    }

    func perform() async throws -> OrdinaryWorkspaceIntentResult {
        throw OrdinaryWorkspaceEntryFailure.unavailable
    }
}

enum OrdinaryWorkspaceEntryFailure: LocalizedError, Equatable {
    case unavailable

    var errorDescription: String? { L10n.string("workspace.entry.unavailable", locale: AppLanguage.system.resolvedLocale) }
}
