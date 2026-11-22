import SwiftUI

/// 已有页面状态旁显示共享命令结果，保留页面自己的状态并抑制重复消息。
struct CoreCommandFeedbackText: View {
    @Environment(\.locale) private var locale
    let session: CoreTaskSession
    var alongside: String? = nil

    var body: some View {
        if let text = session.commandFeedbackText(locale: locale, alongside: alongside) {
            Text(verbatim: text)
                .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("core.command.feedback")
        }
    }
}
