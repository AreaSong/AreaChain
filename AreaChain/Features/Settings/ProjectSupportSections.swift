import AppKit
import SwiftUI

struct ProjectSupportSections: View {
    @Environment(\.locale) private var locale
    @State private var notice: Notice?
    @Bindable private var diagnostics: ProjectDiagnostics
    private let diagnosticsRegistry: ActionRegistry?

    init(diagnostics: ProjectDiagnostics? = nil, diagnosticsRegistry: ActionRegistry? = nil) {
        self.diagnostics = diagnostics ?? .shared
        self.diagnosticsRegistry = diagnosticsRegistry
    }

    private enum Notice {
        case copied
        case copiedBrowserFailed
        case copyFailed
        case linkFailed

        var key: LocalizedStringKey {
            switch self {
            case .copied: "project.support.copied"
            case .copiedBrowserFailed: "project.support.copied.browserFailed"
            case .copyFailed: "project.support.copyFailed"
            case .linkFailed: "project.support.linkFailed"
            }
        }
    }

    var body: some View {
        ProjectVersionSection()

        Section("project.support.section") {
            Button {
                open(ProjectSupport.usageHelp)
            } label: {
                Text("project.support.usage")
            }
            .accessibilityIdentifier("project.support.usage")
            .buttonStyle(DaybookButtonStyle(.quiet))
            .systemPageMarker("project.support.usage")

            Button(action: reportIssue) {
                Text("project.support.issue")
            }
            .accessibilityIdentifier("project.support.issue")
            .buttonStyle(DaybookButtonStyle(.quiet))
            .systemPageMarker("project.support.issue")

            Button {
                open(ProjectSupport.featureRequest)
            } label: {
                Text("project.support.idea")
            }
            .accessibilityIdentifier("project.support.idea")
            .buttonStyle(DaybookButtonStyle(.quiet))
            .systemPageMarker("project.support.idea")

            Text("project.support.boundary")
                .font(DaybookType.subtitle)
                .foregroundStyle(DaybookPalette.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("project.support.boundary")
                .systemPageMarker("project.support.boundary")

            if let notice {
                Text(notice.key)
                    .font(DaybookType.subtitle)
                    .foregroundStyle(DaybookPalette.text.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if diagnostics.available { ProjectDiagnosticSection(diagnostics: diagnostics, invoke: { operation, _ in executeDiagnostic(operation) }) }

        Section("project.about.section") {
            Text("project.about.summary")
                .font(DaybookType.subtitle)
                .foregroundStyle(DaybookPalette.text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("project.about.summary")
                .systemPageMarker("project.about.summary")

            Button {
                open(ProjectSupport.repository)
            } label: {
                Text("project.about.repository")
            }
            .accessibilityIdentifier("project.about.repository")
            .buttonStyle(DaybookButtonStyle(.subtle))
            .systemPageMarker("project.about.repository")

            Button {
                open(ProjectSupport.license)
            } label: {
                Text("project.about.license")
            }
            .accessibilityIdentifier("project.about.license")
            .buttonStyle(DaybookButtonStyle(.subtle))
            .systemPageMarker("project.about.license")
        }
    }

    private var currentEnvironment: ProjectSupport.Environment {
        ProjectSupport.Environment.current(locale: locale)
            .diagnosticValues(unknown: L10n.string("project.diagnostics.unknown", locale: locale))
    }

    private func executeDiagnostic(_ operation: ProjectDiagnosticAction.Operation) {
        let registry = diagnosticsRegistry ?? .shared
        _ = registry.execute(id: ProjectDiagnosticAction.actionID, arguments: operation.arguments, context: .init())
    }

    private func open(_ url: URL) {
        if NSWorkspace.shared.open(url) {
            if notice == .linkFailed { notice = nil }
        } else if notice == nil || notice == .linkFailed {
            notice = .linkFailed
        }
    }

    private func reportIssue() {
        let report = ProjectSupport.environmentReport(currentEnvironment)
        let board = NSPasteboard.general
        board.clearContents()
        let copied = board.setString(report, forType: .string)
        let opened = NSWorkspace.shared.open(ProjectSupport.bugReport)
        switch ProjectSupport.issueHandoff(copied: copied, opened: opened) {
        case .copied: notice = .copied
        case .copiedBrowserFailed: notice = .copiedBrowserFailed
        case .copyFailed: notice = .copyFailed
        }
    }
}

struct ProjectVersionSection: View {
    @Environment(\.locale) private var locale

    var body: some View {
        Section("project.version.section") {
            LabeledContent("project.version") {
                let environment = ProjectSupport.Environment.current(locale: locale)
                    .diagnosticValues(unknown: L10n.string("project.diagnostics.unknown", locale: locale))
                Text(verbatim: environment.versionText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("project.version")
            .systemPageMarker("project.version")
        }
    }
}

struct ProjectDiagnosticSection: View {
    @Environment(\.locale) private var locale
    @State private var owner = UUID()
    @Bindable var diagnostics: ProjectDiagnostics
    var isCurrent: () -> Bool = { true }
    var invoke: (ProjectDiagnosticAction.Operation, UUID) -> Void

    var body: some View {
        Section("project.diagnostics.title") {
            if let preview = diagnostics.previewText {
                Text(verbatim: preview)
                    .font(DaybookType.caption)
                    .foregroundStyle(DaybookPalette.text.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("project.diagnostics.preview")
            }
            Button("project.diagnostics.export") { invoke(.export, owner) }
                .buttonStyle(DaybookButtonStyle(.quiet))
                .accessibilityIdentifier("project.diagnostics.export")
                .systemPageMarker("project.diagnostics.export")
            Button("project.diagnostics.reveal") { invoke(.reveal, owner) }
                .buttonStyle(DaybookButtonStyle(.quiet))
                .disabled(!diagnostics.hasReport)
                .accessibilityIdentifier("project.diagnostics.reveal")
            if let message = diagnostics.messageKey {
                Text(LocalizedStringKey(message))
                    .font(DaybookType.caption)
                    .foregroundStyle(DaybookPalette.text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("project.diagnostics.feedback")
            }
        }
        .onAppear(perform: prepare)
        .onChange(of: locale.identifier) { prepare() }
        .onDisappear { diagnostics.endPreview(owner: owner) }
    }

    private func prepare() { diagnostics.preparePreview(locale: locale, owner: owner, isCurrent: isCurrent) }
}
