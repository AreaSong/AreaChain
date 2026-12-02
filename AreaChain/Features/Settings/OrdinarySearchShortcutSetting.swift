import SwiftUI

struct OrdinarySearchShortcutSetting: View {
    let action: CoreSearchShortcutAction

    var body: some View {
        let store = action.store
        ShortcutRecorder(action: .search, binding: {
            .init(chord: store.value?.chord ?? .unset, isArmed: store.chord != nil)
        }, record: {
            guard let ticket = action.captureSetting() else { return nil }
            return { chord, event in _ = action.apply(.custom(chord), setting: ticket, capturedEvent: event) }
        }, reset: store.canReset ? { apply(.standard) } : nil,
            disable: store.value?.chord != nil ? { apply(.disabled) } : nil,
            helpKey: "shortcut.search.setting.help", windowScoped: true, recordingAvailable: store.value != nil)
        if let result = action.feedback {
            Text(LocalizedStringKey(result.messageKey)).font(DaybookType.caption)
                .accessibilityIdentifier("shortcut.search.setting.feedback")
                .background(SyntaxViewAnchor("syntax.shortcut.search.setting.feedback"))
        } else if store.value == nil {
            Text("shortcut.search.setting.failed").font(DaybookType.caption)
                .accessibilityIdentifier("shortcut.search.setting.feedback")
        }
    }

    private func apply(_ value: OrdinarySearchShortcutValue) {
        guard let ticket = action.captureSetting() else { return }
        _ = action.apply(value, setting: ticket)
    }
}
