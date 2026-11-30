import SwiftUI
import WidgetKit

struct TodayTasksWidget: Widget {
    let kind: String = "AreaChainTodayWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: TodayTasksConfigurationIntent.self,
            provider: TodayTasksTimelineProvider()
        ) { _ in
            TodayTasksWidgetView()
        }
        .configurationDisplayName(WidgetL10n.isChinese ? "今日事项与习惯" : "Today’s Tasks & Habits")
        .description(WidgetWorkspaceEntryFailure.message)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
