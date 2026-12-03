import SwiftUI

/// 工作台「快捷键」页按宿主只装配可编辑的绑定。
struct ShortcutsSettingsView: View {
    private let store: ShortcutStore?
    private let ordinary: CoreSearchShortcutAction?
    @Environment(\.ordinaryLibraryWorkspace) private var library
    @State private var markers: Set<String> = []

    @MainActor
    init(store: ShortcutStore? = nil) {
        self.store = store ?? .shared
        ordinary = nil
    }

    init(ordinary: CoreSearchShortcutAction) {
        self.ordinary = ordinary
        store = nil
    }

    var body: some View {
        DaybookPage(title: "tab.shortcuts", systemImage: "keyboard", minWidth: 420, minHeight: 560) {
            if let ordinary {
                ordinaryForm(ordinary)
            } else if let store {
                legacyForm(store)
            }
        }
        .accessibilityIdentifier("shortcuts.page")
        .accessibilityValue(markers.sorted().joined(separator: " "))
    }

    private func legacyForm(_ store: ShortcutStore) -> some View {
        Form {
            Section {
                Text("shortcut.page.help")
                    .font(DaybookType.subtitle)
                    .foregroundStyle(DaybookPalette.text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("shortcut.page.scope")
                    .font(DaybookType.subtitle)
                    .foregroundStyle(DaybookPalette.text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .systemPageMarker("shortcuts.scope")
            }
            ForEach(ShortcutGroup.allCases, id: \.titleKey) { group in
                Section(LocalizedStringKey(group.titleKey)) {
                    ForEach(group.actions) { action in
                        ShortcutRecorder(action: action, store: store)
                            .systemPageMarker("shortcut.\(action.rawValue)")
                    }
                }
            }
            Section {
                Button("shortcut.resetAll") { store.resetAll() }
                    .buttonStyle(DaybookButtonStyle(.quiet))
                    .systemPageMarker("shortcuts.resetAll")
            }
        }
        .formStyle(.grouped)
        .daybookScroll()
        .systemPageMarkers($markers)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func ordinaryForm(_ action: CoreSearchShortcutAction) -> some View {
        Form {
            Section {
                Text("shortcut.ordinary.help").font(DaybookType.subtitle)
                    .foregroundStyle(DaybookPalette.text.secondary)
                    .systemPageMarker("shortcuts.scope")
                if let library { OrdinarySettingsPreferenceFeedback(library: library) }
                ForEach(ShortcutAction.ordinaryManaged) { item in
                    if let store = action.binding(for: item) {
                        OrdinarySearchShortcutSetting(action: action, item: item, store: store)
                            .systemPageMarker("shortcut." + item.rawValue)
                    }
                }
            }
            Section {
                Button("shortcut.resetAll") { action.resetAllFromPage() }
                    .buttonStyle(DaybookButtonStyle(.quiet))
                    .systemPageMarker("shortcuts.resetAll")
                    .accessibilityIdentifier("shortcut.ordinary.resetAll")
                if let feedback = action.feedback, action.feedbackAction == nil {
                    Text(LocalizedStringKey(feedback.messageKey)).font(DaybookType.caption)
                }
            }
        }
        .formStyle(.grouped)
        .daybookScroll()
        .systemPageMarkers($markers)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
