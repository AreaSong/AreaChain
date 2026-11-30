import AppIntents
import Foundation

/// 手记翻页交互 Intent（上一篇 / 下一篇）
struct DiaryPageIntent: AppIntent {
    static var title: LocalizedStringResource = "切换手记翻页"
    static var description = IntentDescription("在手记小组件中原位翻阅今日的多篇手记")

    @Parameter(title: "翻页方向")
    var direction: String // "next" 或 "prev"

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

    func perform() async throws -> WidgetUnavailableIntentResult {
        throw WidgetWorkspaceEntryFailure.unavailable
    }
}

/// 手记一键微状态 / 心情打卡 Intent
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

    func perform() async throws -> WidgetUnavailableIntentResult {
        throw WidgetWorkspaceEntryFailure.unavailable
    }
}

/// 事项小组件 Tab 切换（待办 / 习惯）
struct TasksTabIntent: AppIntent {
    static var title: LocalizedStringResource = "切换事项分类"
    static var description = IntentDescription("在今日小组件中原位切换显示待办或习惯")

    @Parameter(title: "分类标识")
    var tab: String // "todos" 或 "routines"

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

    func perform() async throws -> WidgetUnavailableIntentResult {
        throw WidgetWorkspaceEntryFailure.unavailable
    }
}
