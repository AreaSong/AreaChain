import AppIntents
import Foundation
import SwiftUI
import WidgetKit

typealias WidgetUnavailableIntentResult = IntentResultContainer<Never, Never, Never, Never>

/// 扩展和主应用是独立进程；该版本的小组件没有已接通的工作台资料来源。
enum WidgetWorkspaceEntryFailure: LocalizedError {
    case unavailable

    static var message: String {
        WidgetL10n.isChinese ? "小组件暂未接入新工作台。" : "Widgets are not connected to the new workspace yet."
    }

    var errorDescription: String? { Self.message }
}

struct WidgetWorkspaceUnavailableView: View {
    var body: some View {
        Text(WidgetWorkspaceEntryFailure.message)
            .font(.callout)
            .multilineTextAlignment(.center)
            .containerBackground(for: .widget) { WidgetDaybookTheme.paperBackground }
            .widgetURL(URL(string: "areachain://workspace"))
    }
}
