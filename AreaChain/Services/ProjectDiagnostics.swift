import AppKit
import Foundation
import Observation
import UserNotifications

/// 预览和导出使用同一份冻结的白名单文本；查看上次报告之前重新核对文件。
@MainActor @Observable
final class ProjectDiagnostics {
    static let shared = ProjectDiagnostics(
        available: AppStartup.policy == .application,
        collect: { locale in
            #if DEBUG
            let role = ProjectSupport.DiagnosticRole.development
            #else
            let role = ProjectSupport.DiagnosticRole.application
            #endif
            return .init(environment: .current(locale: locale), role: role, storage: StoreHealth.shared.diagnosticStorage,
                calendar: CalendarSyncStatus.shared.diagnosticPhase, notification: observedNotification)
        },
        files: { try .applicationFiles() },
        display: { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    )

    private static var observedNotification: ProjectSupport.DiagnosticPermission = .unknown

    static func observeNotification(_ status: UNAuthorizationStatus) {
        switch status {
        case .authorized: observedNotification = .authorized
        case .denied: observedNotification = .denied
        case .notDetermined: observedNotification = .notDetermined
        case .provisional, .ephemeral: observedNotification = .limited
        @unknown default: observedNotification = .unknown
        }
    }

    let available: Bool
    private(set) var previewText: String?
    private(set) var messageKey: String?
    private var lastReport: ProjectDiagnosticFiles.Receipt?
    private var previewLocale: String?
    private let collect: @MainActor (Locale) throws -> ProjectSupport.DiagnosticSnapshot
    private let files: @MainActor () throws -> ProjectDiagnosticFiles
    private let display: @MainActor (URL) -> Void

    var hasReport: Bool { lastReport != nil }

    init(available: Bool, collect: @escaping @MainActor (Locale) throws -> ProjectSupport.DiagnosticSnapshot,
         files: @escaping @MainActor () throws -> ProjectDiagnosticFiles, display: @escaping @MainActor (URL) -> Void) {
        self.available = available
        self.collect = collect
        self.files = files
        self.display = display
    }

    func preparePreview(locale: Locale) {
        guard available else { return }
        if previewLocale != locale.identifier {
            previewText = nil
            previewLocale = locale.identifier
        }
        guard previewText == nil else { return }
        do { _ = try frozenText(locale: locale) }
        catch { reportReadFailure(error) }
    }

    func endPreview() {
        previewLocale = nil
        previewText = nil
    }

    func export(locale: Locale) throws {
        guard available else { throw ProjectDiagnosticFailure.unavailable }
        let text: String
        do { text = try frozenText(locale: locale) }
        catch { reportReadFailure(error); throw error }
        do {
            lastReport = try files().write(Data(text.utf8))
            messageKey = "project.diagnostics.saved"
        } catch { report(error); throw error }
    }

    func reveal() throws {
        guard available else { throw ProjectDiagnosticFailure.unavailable }
        do {
            guard let lastReport else { throw ProjectDiagnosticFailure.noReport }
            try files().reveal(lastReport, using: display)
            messageKey = "project.diagnostics.revealed"
        } catch { report(error); throw error }
    }

    private func frozenText(locale: Locale) throws -> String {
        if let previewText { return previewText }
        let report = try collect(locale).text(locale: locale)
        if previewLocale != nil { previewText = report }
        return report
    }

    private func report(_ error: Error) {
        switch error {
        case ProjectDiagnosticFailure.uncertain: messageKey = "project.diagnostics.uncertain"
        case ProjectDiagnosticFailure.noReport: messageKey = "project.diagnostics.noReport"
        case ProjectDiagnosticFailure.changed: messageKey = "project.diagnostics.changed"
        case ProjectDiagnosticFailure.existingFile: messageKey = "project.diagnostics.existing"
        case ProjectDiagnosticFailure.cancelled, is CancellationError: messageKey = "project.diagnostics.cancelled"
        default: messageKey = "project.diagnostics.failed"
        }
    }

    private func reportReadFailure(_ error: Error) {
        if error is CancellationError || (error as? ProjectDiagnosticFailure) == .cancelled {
            messageKey = "project.diagnostics.cancelled"
        } else {
            messageKey = "project.diagnostics.readFailed"
        }
    }
}
