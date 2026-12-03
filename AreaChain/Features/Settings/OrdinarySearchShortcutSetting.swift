import SwiftUI

struct OrdinarySearchShortcutSetting: View {
    let action: CoreSearchShortcutAction
    let item: ShortcutAction
    let store: OrdinarySearchShortcut

    var body: some View {
        ShortcutRecorder(action: item, binding: {
            .init(chord: store.storedChord ?? .unset, isArmed: store.chord != nil)
        }, record: {
            guard let ticket = action.captureSetting(item) else { return nil }
            return { chord, event in _ = action.apply(.custom(chord), setting: ticket, capturedEvent: event) }
        }, reset: store.canReset ? { apply(.standard) } : nil,
            disable: store.storedChord != nil ? { apply(.disabled) } : nil,
            titleKey: item.ordinarySettingTitleKey, helpKey: item.ordinaryHelpKey, windowScoped: true, recordingAvailable: store.value != nil)
        if let result = action.feedback, action.feedbackAction == item {
            Text(LocalizedStringKey(result.messageKey)).font(DaybookType.caption)
                .accessibilityIdentifier("shortcut.\(item.rawValue).setting.feedback")
                .background(SyntaxViewAnchor("syntax.shortcut.\(item.rawValue).setting.feedback"))
        } else if store.value == nil {
            Text("shortcut.search.setting.failed").font(DaybookType.caption)
                .accessibilityIdentifier("shortcut.\(item.rawValue).setting.feedback")
        }
    }

    private func apply(_ value: OrdinarySearchShortcutValue) {
        guard let ticket = action.captureSetting(item) else { return }
        _ = action.apply(value, setting: ticket)
    }
}
