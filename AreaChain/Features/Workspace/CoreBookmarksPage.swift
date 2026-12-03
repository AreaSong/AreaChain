import ApplicationCore
import CoreContracts
import Domain
import SwiftUI

struct CoreBookmarksPage: View {
    let workspace: CoreWorkspaceSession
    @Bindable var bookmarks: CoreBookmarkSession

    var body: some View {
        DaybookPage(title: "bookmarks.title", systemImage: "bookmark") {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DaybookSpacing.md) {
                    CoreDashboardBackButton(workspace: workspace)
                    Text(LocalizedStringKey(bookmarks.messageKey)).font(DaybookType.caption)
                        .accessibilityIdentifier("bookmarks.feedback")
                    CoreCommandFeedbackText(session: workspace.tasks, alongside: bookmarks.messageKey)
                    if let tombstone = bookmarks.inspectedTombstone, bookmarks.inspectionTab == workspace.navigation.tabGeneration {
                        bookmarkReadOnly(.init(tombstone))
                            .accessibilityIdentifier("bookmarks.recycled.inspection")
                    } else {
                        if let ref = bookmarks.archive?.stoppable { CoreBookmarkOfflineStop(workspace: workspace, request: ref) }
                        if let archive = bookmarks.archive, let reader = archive.reader {
                            CoreBookmarkOfflineReaderView(workspace: workspace, archive: archive, reader: reader).id(reader.id)
                        } else { bookmarkPanels }
                        if bookmarks.archive?.reader == nil { bookmarkList }
                    }
                }
                .padding(DaybookSpacing.md)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bookmarks.page")
        .onAppear { if bookmarks.inspectionTab != workspace.navigation.tabGeneration, !bookmarks.hasLoaded { _ = workspace.invokeBookmark(.refresh) } }
    }

    @ViewBuilder private var bookmarkPanels: some View {
        if let draft = bookmarks.activeDraft {
            draftPanel(draft, new: false)
            if let archive = bookmarks.archive, let value = draft.baseline, !value.isRecycled {
                CoreBookmarkOfflineControls(workspace: workspace, archive: archive, bookmark: value)
            }
        } else { draftPanel(bookmarks.creator, new: true) }
    }

    @ViewBuilder private var bookmarkList: some View {
        ForEach(bookmarks.inactiveDirtyDrafts, id: \.id) { draft in
            if let baseline = draft.baseline {
                button(.open, label: Text(verbatim: baseline.displayTitle), input: .init(snapshot: baseline))
            }
        }
        ForEach(bookmarks.pendingRequests, id: \.self) { request in requestPanel(request) }
        DaybookDivider()
        listControls
        if bookmarks.items.isEmpty {
            DaybookEmptyState(title: bookmarks.recycled ? "bookmarks.recycled.empty" : "bookmarks.active.empty",
                compact: true, alignment: .leading)
        }
        ForEach(bookmarks.items, id: \.reference.object) { row($0) }
        if bookmarks.next != nil { button(.more) }
    }

    private func draftPanel(_ draft: CoreBookmarkDraft, new: Bool) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookSectionHeader(title: new ? "bookmarks.new" : "bookmarks.details", icon: "bookmark")
            if draft.baseline?.isRecycled == true {
                bookmarkReadOnly(draft.text)
            } else {
                CoreBookmarkFields(draft: draft, submit: {
                    _ = workspace.invokeBookmark(.save, input: .init(newDraft: new, draftID: draft.id))
                })
                if let object = draft.baseline?.reference.object { workspace.tagControls(for: object, kind: .bookmark) }
            }
            HStack {
                if draft.baseline?.isRecycled != true { button(.save, input: .init(newDraft: new, draftID: draft.id)) }
                button(.discard, label: !new && !draft.isDirty ? Text("bookmarks.close") : nil,
                    input: .init(newDraft: new, draftID: draft.id))
                if let baseline = draft.baseline, baseline.isRecycled {
                    button(.restore, input: .init(snapshot: baseline)).disabled(draft.isDirty)
                }
            }
        }.id(draft.id)
    }

    private func bookmarkReadOnly(_ text: CoreBookmarkText) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            if !text.title.isEmpty { Text(verbatim: text.title).textSelection(.enabled) }
            Text(verbatim: text.url).textSelection(.enabled)
            if !text.notes.isEmpty { Text(verbatim: text.notes).textSelection(.enabled) }
        }.accessibilityElement(children: .contain)
    }

    private var listControls: some View {
        HStack {
            Button("bookmarks.active") { _ = workspace.invokeBookmark(.list, input: .init(recycled: false)) }
                .buttonStyle(DaybookButtonStyle(bookmarks.recycled ? .quiet : .active, size: .compact))
                .accessibilityIdentifier("bookmarks.active")
                .accessibilityAddTraits(bookmarks.recycled ? [] : [.isSelected])
            Button("bookmarks.recycled") { _ = workspace.invokeBookmark(.list, input: .init(recycled: true)) }
                .buttonStyle(DaybookButtonStyle(bookmarks.recycled ? .active : .quiet, size: .compact))
                .accessibilityIdentifier("bookmarks.recycled")
                .accessibilityAddTraits(bookmarks.recycled ? [.isSelected] : [])
            Spacer(minLength: DaybookSpacing.xs)
            button(.refresh)
        }
    }

    private func row(_ value: BookmarkSnapshot) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            HStack(alignment: .top) {
                button(.open, label: Text(verbatim: value.displayTitle), input: .init(snapshot: value))
                    .accessibilityIdentifier("bookmarks.open." + value.reference.object.object.rawValue.uuidString)
                Spacer(minLength: DaybookSpacing.xs)
                button(value.isRecycled ? .restore : .recycle, input: .init(snapshot: value))
            }
            Text(verbatim: value.url).font(DaybookType.caption).lineLimit(2).textSelection(.enabled)
                .foregroundStyle(DaybookPalette.text.secondary)
        }
        .padding(DaybookSpacing.sm)
        .daybookSurface(.card)
    }

    private func requestPanel(_ request: CommitRequestRef) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            Text("bookmarks.uncertain").font(DaybookType.caption)
            Text(verbatim: request.request.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
            Text(verbatim: request.invocation.rawValue.uuidString).font(DaybookType.caption).textSelection(.enabled)
            HStack { button(.resolve, input: .init(request: request)); button(.retry, input: .init(request: request)) }
        }
    }

    private func button(_ operation: CoreBookmarkOperation, label: Text? = nil, input: CoreBookmarkActionInput = .init()) -> some View {
        Button {
            _ = workspace.invokeBookmark(operation, input: input)
        } label: {
            label ?? Text(LocalizedStringKey(operation.titleKey))
        }
        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        .accessibilityIdentifier(operation.id)
    }
}

private struct CoreBookmarkFields: View {
    @Bindable var draft: CoreBookmarkDraft
    let submit: () -> Void
    @Environment(\.locale) private var locale
    @State private var urlFocused = false
    @State private var titleFocused = false

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            field($draft.text.url, key: "bookmarks.url", id: "bookmarks.url", focus: $urlFocused)
            field($draft.text.title, key: "bookmarks.manualTitle", id: "bookmarks.manualTitle", focus: $titleFocused)
            Text("bookmarks.notes").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
            CoreDocumentTextInput(text: $draft.text.notes, placeholder: L10n.string("bookmarks.notes", locale: locale), submit: submit)
                .frame(minHeight: DaybookMetrics.inputHeight * 2)
                .accessibilityLabel(Text("bookmarks.notes"))
                .accessibilityIdentifier("bookmarks.notes")
        }
    }

    private func field(_ text: Binding<String>, key: String.LocalizationValue, id: String, focus: Binding<Bool>) -> some View {
        DaybookInputShell(kind: .editor, focused: focus.wrappedValue, leading: { EmptyView() }, field: {
            DaybookTextField(text: text, placeholder: L10n.string(key, locale: locale), focus: focus, onSubmit: submit,
                allowsShiftNewline: false).accessibilityIdentifier(id)
        }, trailing: { EmptyView() })
    }
}
