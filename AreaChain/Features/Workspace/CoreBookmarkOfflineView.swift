import CoreContracts
import Domain
import SwiftUI

struct CoreBookmarkOfflineStop: View {
    let workspace: CoreWorkspaceSession
    let request: CommitRequestRef

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            Button("bookmarks.offline.action.snapshot-stop") { workspace.invokeBookmarkArchive(.stop, input: .init(request: request)) }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                .accessibilityIdentifier("bookmark.snapshot-stop")
            Text(verbatim: request.request.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
            Text(verbatim: request.invocation.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
        }
    }
}

struct CoreBookmarkOfflineControls: View {
    let workspace: CoreWorkspaceSession
    let archive: CoreBookmarkArchiveSession
    let bookmark: BookmarkSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookSectionHeader(title: "bookmarks.offline.history", icon: "doc.text")
            ViewThatFits(in: .horizontal) {
                HStack { controls }
                VStack(alignment: .leading) { controls }
            }
            if archive.owner == bookmark.reference.object {
                Text(LocalizedStringKey(archive.messageKey)).font(DaybookType.caption)
                    .accessibilityIdentifier("bookmarks.offline.feedback")
                ForEach(archive.versions, id: \.version) { snapshot in
                    HStack {
                        Button {
                            workspace.invokeBookmarkArchive(.open, input: .init(bookmark: bookmark, revision: snapshot.version.contentRevision))
                        } label: {
                            HStack {
                                Text(snapshot.capturedAt.value, format: .dateTime.year().month().day().hour().minute().second())
                                if snapshot.isPartial { Text("bookmarks.offline.partial.label").font(DaybookType.caption) }
                            }
                        }.accessibilityIdentifier("bookmarks.offline.version")
                        Button("bookmarks.offline.action.snapshot-resolve") {
                            workspace.invokeBookmarkArchive(.resolve, input: .init(bookmark: bookmark, revision: snapshot.version.contentRevision))
                        }
                        .accessibilityIdentifier("bookmark.snapshot-resolve.version")
                        .disabled(archive.work != nil)
                    }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                }
                if archive.next != nil { button(.more) }
                ForEach(archive.pending, id: \.self) { reference in
                    VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                        Text(verbatim: reference.request.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
                        Text(verbatim: reference.invocation.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
                        HStack { button(.resolve, request: reference); button(.retry, request: reference) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if archive.canFetch { button(.fetch) }
        button(.list)
    }

    private func button(_ operation: CoreBookmarkArchiveOperation, request: CommitRequestRef? = nil) -> some View {
        Button(LocalizedStringKey(operation.titleKey)) {
            let input = request.map { CoreBookmarkArchiveActionInput(request: $0) } ?? .init(bookmark: bookmark)
            workspace.invokeBookmarkArchive(operation, input: input)
        }
        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        .accessibilityIdentifier(operation.id)
        .disabled(archive.work != nil && operation != .list)
    }
}

struct CoreBookmarkOfflineReaderView: View {
    let workspace: CoreWorkspaceSession
    let archive: CoreBookmarkArchiveSession
    let reader: CoreBookmarkArchiveReader

    var body: some View {
        let snapshot = reader.snapshot
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            HStack {
                DaybookSectionHeader(title: "bookmarks.offline.reading", icon: "doc.text")
                Spacer()
                Button("bookmarks.offline.action.snapshot-close") {
                    workspace.invokeBookmarkArchive(.close, input: .init(readerID: reader.id))
                }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier("bookmark.snapshot-close")
            }
            Text(snapshot.capturedAt.value, format: .dateTime.year().month().day().hour().minute().second()).font(DaybookType.caption)
            source("bookmarks.offline.originalURL", snapshot.originalURL)
            source("bookmarks.offline.finalURL", snapshot.finalURL)
            if snapshot.isPartial {
                Text("bookmarks.offline.partial").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            }
            CoreDocumentEditor(editor: reader.editor, actions: actions, readOnly: true, allowsLocationOpen: false, showsBlockControls: false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bookmarks.offline.reader")
    }

    private var actions: CoreDocumentEditorActions {
        var actions = workspace.documentActions(reader.editor, save: {}, discard: {})
        let images = Dictionary(uniqueKeysWithValues: reader.snapshot.images.map { ($0.block, $0) })
        actions.readOnlyBlock = { block in
            images[block.id].map { entry in
                AnyView(CoreBookmarkArchivedImage(entry: entry, archive: archive, readerID: reader.id, open: {
                    workspace.openBookmarkReaderContent(.fixed($0), position: .object, archive: archive, readerID: reader.id)
                }))
            }
        }
        actions.locate = { position in
            workspace.openBookmarkReaderContent(.fixed(reader.snapshot.version), position: position, archive: archive, readerID: reader.id)
        }
        return actions
    }

    private func source(_ label: LocalizedStringKey, _ url: String) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            Text(label).font(DaybookType.caption)
            Text(verbatim: url).font(DaybookType.caption).textSelection(.enabled)
        }
    }
}

private struct CoreBookmarkArchivedImage: View {
    let entry: BookmarkOfflineImage
    let archive: CoreBookmarkArchiveSession
    let readerID: UUID
    let open: (ContentVersionRef) -> Void
    @State private var visual: CoreResourceVisual?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            if case .omitted(let reason) = entry.outcome {
                Text(LocalizedStringKey("bookmarks.offline.image." + reason.rawValue))
                    .accessibilityIdentifier("bookmarks.offline.omittedImage")
            } else if case .retained(let ref) = entry.outcome, case .image(let image) = visual {
                Image(image, scale: 1, label: entry.alt.isEmpty ? Text("bookmarks.offline.image.label") : Text(verbatim: entry.alt))
                    .resizable().scaledToFit()
                    .frame(maxWidth: CGFloat(image.width), maxHeight: CGFloat(image.height))
                    .accessibilityIdentifier("bookmarks.offline.fixedImage")
                Button("bookmarks.offline.image.open") { open(ref) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier("bookmarks.offline.openImage")
            } else if failed {
                Text("bookmarks.offline.image.unavailable")
            } else {
                ProgressView().accessibilityLabel(Text("bookmarks.offline.image.loading"))
            }
            if !entry.alt.isEmpty { Text(verbatim: entry.alt).textSelection(.enabled) }
        }
        .font(DaybookType.caption)
        .task(id: entry.block) {
            guard case .retained(let ref) = entry.outcome else { return }
            do {
                let loaded = try await archive.image(ref, readerID: readerID)
                if !Task.isCancelled {
                    if case .image = loaded { visual = loaded }
                    else { failed = true }
                }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
