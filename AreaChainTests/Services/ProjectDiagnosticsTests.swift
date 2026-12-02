import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized) @MainActor
struct ProjectDiagnosticsTests {
    @Test func buttonArgumentsAndFullCommandsShareTheSameFrozenReport() throws {
        let f = try ProjectDiagnosticFixture(); defer { f.close() }
        f.diagnostics.preparePreview(locale: f.locale)
        let frozen = try #require(f.diagnostics.previewText)
        #expect(f.collectCount == 1 && !f.filesExist)
        #expect(frozen.contains("Storage: Unknown") && frozen.contains("Notifications: Unknown"))
        f.sourceState = .denied
        let command = f.registry.executeCLI("/diagnostics export", context: .init())
        let button = f.registry.execute(id: ProjectDiagnosticAction.actionID,
            arguments: ProjectDiagnosticAction.Operation.export.arguments, context: .init())
        #expect(command.isSuccess && button.isSuccess)
        #expect(f.collectCount == 1 && f.filesCount == 2)
        let reports = try f.reports()
        let payloads = try reports.map { try Data(contentsOf: $0) }
        #expect(reports.count == 2 && payloads.allSatisfy { $0 == Data(frozen.utf8) })
        #expect(reports.allSatisfy { $0.lastPathComponent.hasPrefix("areachain-diagnostics-") && $0.pathExtension == "txt" })
        #expect(f.displayed.isEmpty && f.registry.historyStore.appliedEntries.isEmpty)
        let reveal = f.registry.executeCLI("/diagnostics reveal", context: .init())
        #expect(reveal.isSuccess && f.displayed.count == 1 && reports.contains { $0.path == f.displayed.first?.path })
        f.diagnostics.endPreview()
        #expect(f.diagnostics.previewText == nil && f.diagnostics.hasReport)
        try f.diagnostics.export(locale: f.locale)
        #expect(f.collectCount == 2 && f.diagnostics.previewText == nil)
        let updated = try f.reports()
        let newReport = try #require(updated.first { !reports.contains($0) })
        let text = try String(contentsOf: newReport, encoding: .utf8)
        #expect(text.contains("Notifications: Denied"))
    }

    @Test func highestExternalPolicyAndUnsupportedLocalArgumentsNeverCollectWriteOrReveal() throws {
        let f = try ProjectDiagnosticFixture(); defer { f.close() }
        let name = "areachain.diagnostic-gateway." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let gateway = ExternalActionGateway(defaults: defaults, registry: f.registry)
        gateway.policy = .allIncludingSystem
        for operation in ["export", "reveal"] {
            #expect(!gateway.executeAction(identifierOrCommand: "diagnostics.report", rawArguments: operation).succeeded)
            #expect(!gateway.executeCLI("/diagnostics " + operation, context: .init(host: "workspace")).succeeded)
            let url = try #require(URL(string: "areachain://cli?cmd=diagnostics%20" + operation))
            #expect(!gateway.execute(url: url, context: .init(host: "workspace")).succeeded)
        }
        for target in ["areachain://action/diagnostics.report?operation=export", "areachain://diagnostics?operation=reveal"] {
            let url = try #require(URL(string: target))
            #expect(!gateway.execute(url: url).succeeded)
        }
        for invalid in ["/diagnostics", "/diagnostics write", "/diagnostics export ../../path", "/diagnostics export --path /tmp/secret",
                        "/diagnostics export // note-body", "private item > diagnostics reveal"] {
            let rejected = f.registry.executeCLI(invalid, context: .init())
            #expect(!rejected.isSuccess && rejected.message?.contains("secret") != true)
        }
        #expect(!f.registry.executeCLI("/diagnostics reveal", context: .init()).isSuccess)
        #expect(f.collectCount == 0 && f.filesCount == 0 && !f.filesExist && f.displayed.isEmpty)
    }

    @Test func readWriteCancellationAndUncertaintyOnlyUseFixedStatusCopy() throws {
        let f = try ProjectDiagnosticFixture(); defer { f.close() }
        f.readIssue = .sentinel
        #expect(!f.registry.executeCLI("/diagnostics export", context: .init()).isSuccess)
        #expect(f.diagnostics.messageKey == "project.diagnostics.readFailed" && f.filesCount == 0)
        f.readIssue = nil
        for (failure, key) in [(ProjectDiagnosticFailure.failed, "failed"), (.cancelled, "cancelled"), (.uncertain, "uncertain")] {
            f.outputIssue = failure
            let denied = f.registry.executeCLI("/diagnostics export", context: .init())
            #expect(!denied.isSuccess && f.diagnostics.messageKey == "project.diagnostics." + key)
            #expect(denied.message?.contains(DiagnosticSentinel.sentinel.localizedDescription) != true)
            #expect(!f.diagnostics.hasReport && !f.filesExist)
        }
        f.outputIssue = nil
        let report = f.registry.executeCLI("/诊断 导出", context: .init())
        #expect(report.isSuccess && f.diagnostics.hasReport)
    }

    @Test func malformedEnvironmentValuesAndUnknownObservationsDoNotEnterReports() {
        let sentinel = "private /Users/example/body token"
        let snapshot = ProjectSupport.DiagnosticSnapshot(
            environment: .init(appVersion: sentinel, buildNumber: sentinel, macOSVersion: sentinel, interfaceLanguage: sentinel),
            role: .unknown, storage: .unknown, calendar: nil, notification: .unknown)
        for identifier in ["en", "zh-Hans"] {
            let report = snapshot.text(locale: Locale(identifier: identifier))
            #expect(!report.contains(sentinel) && !report.contains("/Users") && !report.contains("token"))
            #expect(report.components(separatedBy: "\n").count == 8)
        }
    }

    @Test func absentOrMalformedVersionMetadataRemainsUnknownAtCollection() {
        let en = Locale(identifier: "en")
        let collected = ProjectSupport.Environment.observed(appVersion: nil, buildNumber: "12...3",
            system: .init(majorVersion: 26, minorVersion: 1, patchVersion: 0), locale: en)
        let safe = collected.diagnosticValues(unknown: "Unknown")
        #expect(safe.appVersion == "Unknown" && safe.buildNumber == "Unknown")
        #expect(safe.macOSVersion == "26.1.0" && safe.interfaceLanguage == "en")
    }

    @Test func aRetiredPreviewCannotPublishOrDismissTheNewOwner() throws {
        let f = try ProjectDiagnosticFixture(); defer { f.close() }
        let retired = UUID(), current = UUID()
        f.afterCollect = {
            f.sourceState = .denied
            f.diagnostics.preparePreview(locale: Locale(identifier: "zh-Hans"), owner: current)
        }
        f.diagnostics.preparePreview(locale: f.locale, owner: retired)
        f.diagnostics.endPreview(owner: retired)
        #expect(f.diagnostics.ownsPreview(current) && !f.diagnostics.ownsPreview(retired))
        #expect(f.diagnostics.previewText?.contains("通知权限：已拒绝") == true && f.collectCount == 2)
        #expect(f.diagnostics.messageKey == nil && !f.filesExist)
    }

    @Test func ordinaryExportDoesNotReuseAPreviewFromThePreviousLanguage() throws {
        let f = try ProjectDiagnosticFixture(); defer { f.close() }
        f.diagnostics.preparePreview(locale: f.locale, owner: UUID())
        let english = try #require(f.diagnostics.previewText)
        f.sourceState = .denied
        try f.diagnostics.export(locale: .init(identifier: "zh-Hans"), matchingPreviewLocale: true)
        let report = try #require(f.reports().first)
        let bytes = try String(contentsOf: report, encoding: .utf8)
        #expect(bytes.contains("通知权限：已拒绝") && bytes.contains("Interface language: zh-Hans"))
        #expect(f.diagnostics.previewText == english && f.collectCount == 2)
    }
}

@Suite(.serialized) @MainActor
struct ProjectDiagnosticFileTests {
    @Test func verifiesActualBytesAndRefusesOverwriteOrReplacedFile() throws {
        let f = try ProjectDiagnosticFixture(); defer { f.close() }
        let files = f.files, id = UUID()
        let bytes = Data("Synthetic report".utf8)
        let receipt = try files.write(bytes, id: id)
        let reports = try f.reports()
        let original = try #require(reports.first)
        let written = try Data(contentsOf: original)
        #expect(written == bytes)
        #expect(throws: ProjectDiagnosticFailure.existingFile) { try files.write(Data("Replacement".utf8), id: id) }
        let after = try Data(contentsOf: original)
        #expect(after == bytes)
        try files.reveal(receipt) { f.displayed.append($0) }
        #expect(f.displayed.count == 1)
        try Data("changed report!!!".utf8).write(to: original)
        #expect(throws: ProjectDiagnosticFailure.changed) { try files.reveal(receipt) { f.displayed.append($0) } }
        #expect(f.displayed.count == 1)
    }

    @Test func refusesLinkedReportFolderLeafAndHardLinkedReceipt() throws {
        let f = try ProjectDiagnosticFixture(); defer { f.close() }
        try FileManager.default.createDirectory(at: f.support, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let outside = f.root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: f.output, withDestinationURL: outside)
        let bytes = Data("Synthetic report".utf8)
        #expect(throws: ProjectDiagnosticFailure.unavailable) { try f.files.write(bytes) }
        let externalItems = try FileManager.default.contentsOfDirectory(atPath: outside.path)
        #expect(externalItems.isEmpty)
        try FileManager.default.removeItem(at: f.output)
        let first = try f.files.write(bytes)
        let reports = try f.reports()
        let original = try #require(reports.first)
        let linked = outside.appendingPathComponent("hardlink.txt")
        try FileManager.default.linkItem(at: original, to: linked)
        #expect(throws: ProjectDiagnosticFailure.changed) { try f.files.reveal(first) { f.displayed.append($0) } }
        let id = UUID()
        let name = "areachain-diagnostics-" + id.uuidString.lowercased() + ".txt"
        try FileManager.default.createSymbolicLink(at: f.output.appendingPathComponent(name), withDestinationURL: linked)
        #expect(throws: ProjectDiagnosticFailure.existingFile) { try f.files.write(bytes, id: id) }
        #expect(f.displayed.isEmpty)
    }
}

enum DiagnosticSentinel: LocalizedError {
    case sentinel
    var errorDescription: String? { "/Users/sentinel/private-body token" }
}

@MainActor final class ProjectDiagnosticFixture {
    let root: URL
    let locale: Locale
    var support: URL { root.appendingPathComponent("Application Support", isDirectory: true) }
    var output: URL { support.appendingPathComponent(ProjectDiagnosticFiles.folderName, isDirectory: true) }
    var files: ProjectDiagnosticFiles { .init(applicationSupport: support) }
    var filesExist: Bool { FileManager.default.fileExists(atPath: support.path) }
    let registry = ActionRegistry(historyStore: .inMemory(), registerBuiltins: false)
    var readIssue: DiagnosticSentinel?
    var outputIssue: ProjectDiagnosticFailure?
    var collectCount = 0
    var filesCount = 0
    var sourceState = ProjectSupport.DiagnosticPermission.unknown
    var displayed: [URL] = []
    var afterCollect: (() -> Void)?
    var beforeFiles: (() -> Void)?

    var destination: ProjectDiagnostics.Output {
        .init(files: { [unowned self] in
            filesCount += 1
            let callback = beforeFiles; beforeFiles = nil; callback?()
            if let outputIssue { throw outputIssue }
            return files
        }, display: { [unowned self] in displayed.append($0) })
    }

    lazy var diagnostics: ProjectDiagnostics = {
        let output = destination
        return .init(available: true, collect: { [unowned self] locale in
            collectCount += 1
            if let readIssue { throw readIssue }
            let snapshot = ProjectSupport.DiagnosticSnapshot(environment: .init(appVersion: "1.2.3", buildNumber: "11",
                macOSVersion: "26.6.2", interfaceLanguage: locale.identifier), role: .testing, storage: .unknown,
                calendar: nil, notification: sourceState)
            let callback = afterCollect; afterCollect = nil; callback?()
            return snapshot
        }, files: output.files, display: output.display)
    }()

    init(language: String = "en") throws {
        locale = .init(identifier: language)
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("AreaChain-Diagnostics-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        registry.register([ProjectDiagnosticAction(diagnostics: diagnostics, locale: { [locale] in locale })])
    }

    func close() { try? FileManager.default.removeItem(at: root) }
    func reports() throws -> [URL] { try FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil) }
}
