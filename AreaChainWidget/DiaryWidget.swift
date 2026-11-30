import Foundation
import SwiftUI
import WidgetKit

// MARK: - Widget Diary Item

struct WidgetDiaryItem: Identifiable, Hashable {
    var id: UUID
    var text: String
    var timeText: String
    var isPinned: Bool
    var isPrivate: Bool
    var charCount: Int
}

// MARK: - Diary Timeline Entry

struct DiaryTimelineEntry: TimelineEntry {
    var date: Date
    var notes: [WidgetDiaryItem]
    var totalWordCount: Int
    var activePageIndex: Int = 0
    var isDebug: Bool = false
    var isPlaceholder: Bool = false

    static var empty: DiaryTimelineEntry {
        DiaryTimelineEntry(date: Date(), notes: [], totalWordCount: 0, activePageIndex: 0, isDebug: false, isPlaceholder: false)
    }

    static var placeholder: DiaryTimelineEntry {
        DiaryTimelineEntry(
            date: Date(),
            notes: [
                WidgetDiaryItem(
                    id: UUID(),
                    text: "思考了新版本的桌面交互架构，轻量与心流至关重要。下午重点推进手记模块的视觉优化。",
                    timeText: "14:30",
                    isPinned: true,
                    isPrivate: false,
                    charCount: 42
                ),
                WidgetDiaryItem(
                    id: UUID(),
                    text: "晨间阅读笔记：保持代码的清晰与纯粹，没有变化需求就不抽象。",
                    timeText: "09:15",
                    isPinned: false,
                    isPrivate: false,
                    charCount: 30
                )
            ],
            totalWordCount: 72,
            activePageIndex: 0,
            isDebug: false,
            isPlaceholder: true
        )
    }
}

// MARK: - Diary Timeline Provider

struct DiaryTimelineProvider: AppIntentTimelineProvider {
    typealias Entry = DiaryTimelineEntry
    typealias Intent = DiaryConfigurationIntent

    func placeholder(in context: Context) -> DiaryTimelineEntry {
        DiaryTimelineEntry.placeholder
    }

    func snapshot(for configuration: DiaryConfigurationIntent, in context: Context) async -> DiaryTimelineEntry {
        let isDebug = configuration.environment == .debug
        return fetchDiaryEntry(isDebug: isDebug)
    }

    func timeline(for configuration: DiaryConfigurationIntent, in context: Context) async -> Timeline<DiaryTimelineEntry> {
        let isDebug = configuration.environment == .debug
        let entry = fetchDiaryEntry(isDebug: isDebug)
        return Timeline(entries: [entry], policy: .never)
    }

    private func fetchDiaryEntry(isDebug: Bool) -> DiaryTimelineEntry {
        var entry = DiaryTimelineEntry.empty
        entry.isDebug = isDebug
        return entry
    }
}

// MARK: - Diary Widget Definition

struct DiaryWidget: Widget {
    let kind: String = "AreaChainDiaryWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: DiaryConfigurationIntent.self,
            provider: DiaryTimelineProvider()
        ) { _ in
            DiaryWidgetView()
        }
        .configurationDisplayName(WidgetL10n.diaryWidgetDisplayName)
        .description(WidgetWorkspaceEntryFailure.message)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
