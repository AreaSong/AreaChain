import AppKit
import Foundation
import Observation
import UserNotifications

/// 预览和导出使用同一份冻结的白名单文本；查看上次报告之前重新核对文件。
@MainActor @Observable
final class ProjectDiagnostics {
    struct Output {
        let files: @MainActor () throws -> ProjectDiagnosticFiles
        let display: @MainActor (URL) -> Void

        static let application = Self(files: { try .applicationFiles() },
            display: { NSWorkspace.shared.activateFileViewerSelecting([$0]) })
    }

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
        files: Output.application.files, display: Output.application.display
    )

    static func ordinary(shell: OrdinaryLibraryWorkspaceSession, output: Output) -> ProjectDiagnostics? {
        let role: ProjectSupport.DiagnosticRole
        switch AppStartup.policy {
        case .application: role = .application
        case .testing: role = .testing
        default: return nil
        }
        return .init(available: true, collect: { [weak shell] locale in
            .init(environment: .current(locale: locale), role: role, storage: shell?.workspace == nil ? .unknown : .opened,
                calendar: nil, notification: .unknown)
        }, files: output.files, display: output.display)
    }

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
    private struct Preview {
        let owner: UUID?
        let id = UUID()
        let locale: String
        let isCurrent: () -> Bool
        var text: String?
    }

    var previewText: String? { preview?.isCurrent() == true ? preview?.text : nil }
    private(set) var messageKey: String?
    private var lastReport: ProjectDiagnosticFiles.Receipt?
    private var preview: Preview?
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

    func preparePreview(locale: Locale, owner: UUID? = nil, isCurrent: @escaping () -> Bool = { true }) {
        guard available, isCurrent() else { return }
        if preview == nil || preview?.owner != owner || preview?.locale != locale.identifier || preview?.isCurrent() != true {
            preview = .init(owner: owner, locale: locale.identifier, isCurrent: isCurrent)
        }
        guard previewText == nil else { return }
        let id = preview?.id
        do { _ = try frozenText(locale: locale, isCurrent: isCurrent) }
        catch {
            if preview?.id == id, isCurrent() { reportReadFailure(error) }
        }
    }

    func endPreview(owner: UUID? = nil) {
        if preview?.owner == owner { preview = nil }
    }

    func ownsPreview(_ owner: UUID) -> Bool {
        preview?.owner == owner && preview?.isCurrent() == true
    }

    func export(locale: Locale, matchingPreviewLocale: Bool = false, isCurrent: () -> Bool = { true }) throws {
        try requireCurrent(isCurrent)
        let text: String
        do { text = try frozenText(locale: locale, matchingPreviewLocale: matchingPreviewLocale, isCurrent: isCurrent) }
        catch {
            if isCurrent() { reportReadFailure(error) }
            throw error
        }
        do {
            let destination = try files()
            try requireCurrent(isCurrent)
            lastReport = try destination.write(Data(text.utf8))
            messageKey = "project.diagnostics.saved"
        } catch {
            if isCurrent() { report(error) }
            throw error
        }
    }

    func reveal(isCurrent: () -> Bool = { true }) throws {
        try requireCurrent(isCurrent)
        do {
            guard let lastReport else { throw ProjectDiagnosticFailure.noReport }
            let destination = try files()
            try requireCurrent(isCurrent)
            try destination.reveal(lastReport, using: display)
            if isCurrent() { messageKey = "project.diagnostics.revealed" }
        } catch {
            if isCurrent() { report(error) }
            throw error
        }
    }

    private func requireCurrent(_ isCurrent: () -> Bool) throws {
        guard available, isCurrent() else { throw ProjectDiagnosticFailure.unavailable }
    }

    private func frozenText(locale: Locale, matchingPreviewLocale: Bool = false, isCurrent: () -> Bool) throws -> String {
        if preview?.isCurrent() == false { preview = nil }
        let matchesLocale = !matchingPreviewLocale || preview?.locale == locale.identifier
        if matchesLocale, let previewText { return previewText }
        let id = preview?.id
        let report = try collect(locale).text(locale: locale)
        try requireCurrent(isCurrent)
        guard preview?.id == id, preview?.isCurrent() != false else { throw ProjectDiagnosticFailure.unavailable }
        if matchesLocale { preview?.text = report }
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
