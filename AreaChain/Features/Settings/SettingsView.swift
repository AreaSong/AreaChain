import ServiceManagement
import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(AppPreferences.self) private var prefs
    @Environment(\.ordinaryLibraryWorkspace) private var ordinaryLibrary
    var observesSystemStatus = true
    var appearanceChoice: ((LocalPreferenceValue, AppearanceLanguageAction.Kind) -> String?)?
    var searchShortcutAction: CoreSearchShortcutAction?
    @State private var markers: Set<String> = []

    var body: some View {
        DaybookPage(title: "window.settings", minWidth: 420, minHeight: 560) {
            if let appearanceChoice {
                Form {
                    Section("settings.chrome") {
                        AppearanceLanguageSettingsControls(prefs: prefs, apply: appearanceChoice)
                    }
                    if let searchShortcutAction { OrdinarySearchShortcutSetting(action: searchShortcutAction) }
                    if let ordinaryLibrary {
                        OrdinarySettingsPreferenceFeedback(library: ordinaryLibrary)
                        ProjectVersionSection()
                        if let action = ordinaryLibrary.registry.action(for: ProjectDiagnosticAction.actionID) as? ProjectDiagnosticAction {
                            let tab = ordinaryLibrary.navigation.tabGeneration
                            ProjectDiagnosticSection(diagnostics: action.diagnostics, isCurrent: { [weak action] in
                                action?.captureSetting(requiresKey: false) == tab
                            }, invoke: { [weak action] operation, owner in action?.invokeSetting(operation, tab: tab, owner: owner) })
                        }
                    }
                }
                .formStyle(.grouped)
                .daybookScroll()
                .systemPageMarkers($markers)
            } else {
                SystemSettingsForm(observesSystemStatus: observesSystemStatus, markers: $markers)
            }
        }
        .navigationTitle("AreaChain")
        .accessibilityIdentifier("settings.preferences")
        .accessibilityValue(markers.sorted().joined(separator: " "))
    }
}

private struct OrdinarySettingsPreferenceFeedback: View {
    @Bindable var library: OrdinaryLibraryWorkspaceSession
    @Environment(\.locale) private var locale

    var body: some View {
        if let tasks = library.workspace?.tasks {
            if tasks.messageKey.hasPrefix("pref.feedback.") {
                CoreCommandFeedbackText(session: tasks)
                    .background(SyntaxViewAnchor("syntax.settings.preference.feedback"))
            }
        } else if library.messageKey.hasPrefix("pref.feedback.") {
            Text(verbatim: library.feedbackText(locale: locale))
                .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .background(SyntaxViewAnchor("syntax.settings.preference.feedback"))
        }
    }
}

private struct SystemSettingsForm: View {
    @Environment(AppPreferences.self) private var prefs
    @Environment(\.locale) private var locale

    let observesSystemStatus: Bool
    @Binding var markers: Set<String>
    @State private var launchesAtLogin = false
    @State private var loginNeedsApproval = false
    @State private var statusMessage: String?
    @State private var notifyStatus: UNAuthorizationStatus = .notDetermined
    @Bindable private var syncStatus = CalendarSyncStatus.shared

    var body: some View {
        settingsForm
            .onAppear {
                guard observesSystemStatus else { return }
                refreshLoginItem()
                Task { notifyStatus = await NotificationScheduler.shared.currentStatus() }
            }
    }

    private var settingsForm: some View {
        Form {
            GeneralSettingsSection(
                prefs: prefs,
                launchesAtLogin: $launchesAtLogin,
                loginNeedsApproval: loginNeedsApproval,
                statusMessage: statusMessage,
                onUpdateLoginItem: updateLoginItem
            )
            SyncSettingsSection(
                prefs: prefs,
                notifyStatus: $notifyStatus,
                notifyStatusText: notifyStatusText,
                calendarSyncStatusText: calendarSyncStatusText,
                onRequestNotifyAuth: requestNotificationAuth
            )
            ProjectSupportSections()
        }
        .formStyle(.grouped)
        .daybookScroll()
        .systemPageMarkers($markers)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func requestNotificationAuth() {
        Task {
            await NotificationScheduler.shared.requestAuthorizationAndRefresh()
            notifyStatus = await NotificationScheduler.shared.currentStatus()
        }
    }

    private var notifyStatusText: String {
        switch notifyStatus {
        case .authorized, .provisional, .ephemeral:
            return L10n.string("settings.notify.status.on", locale: locale)
        case .denied:
            return L10n.string("settings.notify.status.denied", locale: locale)
        default:
            return L10n.string("settings.notify.status.off", locale: locale)
        }
    }

    private var calendarSyncStatusText: String? {
        guard prefs.syncCalendarEvents else { return nil }
        switch syncStatus.phase {
        case .off:
            return nil
        case .synced:
            let stamp = syncStatus.lastSyncedAt.map { ClockLabel.created($0, locale: locale) }
            let head = L10n.string("settings.calendar.sync.status.ok", locale: locale)
            if let stamp {
                return head + " · " + stamp
            }
            return head
        default:
            return L10n.string(
                String.LocalizationValue(stringLiteral: syncStatus.phase.messageKey),
                locale: locale
            )
        }
    }

    private func updateLoginItem(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            statusMessage = nil
        } catch {
            statusMessage = error.localizedDescription
        }
        refreshLoginItem()
    }

    private func refreshLoginItem() {
        let status = SMAppService.mainApp.status
        launchesAtLogin = status == .enabled
        loginNeedsApproval = status == .requiresApproval
    }
}
