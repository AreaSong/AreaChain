import CoreContracts
import SwiftUI

/// 导航预览仍使用共享正文组件；显示的是端口已定位的确切快照，不另开编辑会话。
struct CoreObjectPreviewView: View {
    @Bindable var workspace: CoreWorkspaceSession
    @Environment(\.locale) private var locale

    var body: some View {
        if let resource = workspace.resourcePreview {
            DaybookPage(title: "content.preview", systemImage: "doc.text.magnifyingglass") {
                HStack {
                    Spacer()
                    if workspace.currentDashboardReturn != nil { CoreDashboardBackButton(workspace: workspace) }
                    else { closeButton { workspace.resourcePreview?.id == resource.id } }
                }
                CoreCommandFeedbackText(session: workspace.tasks)
                ScrollView {
                    CoreResourcePreviewView(workspace: workspace, presentation: resource)
                    backlinkList
                }
            }.accessibilityElement(children: .contain)
            .accessibilityIdentifier("content.object.preview")
        } else if let preview = workspace.preview {
            let tab = workspace.navigation.tabGeneration, port = workspace.tasks.documentPortGeneration
            DaybookPage(title: "content.preview", systemImage: "doc.text.magnifyingglass") {
                HStack(alignment: .firstTextBaseline, spacing: DaybookSpacing.sm) {
                    Text(preview.object.title ?? L10n.string("content.untitled", locale: locale))
                        .font(DaybookType.title).textSelection(.enabled)
                    Spacer(minLength: DaybookSpacing.sm)
                    if preview.definition != nil {
                        Button("core.task.definition.edit") { workspace.editPreviewedTask(preview, tab: tab, port: port) }
                            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                            .accessibilityIdentifier("core.task.definition.edit")
                    }
                    closeButton { workspace.preview === preview }
                }
                Text(verbatim: workspace.tasks.feedbackText(locale: locale))
                    .font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("content.preview.feedback")
                ScrollView {
                    VStack(alignment: .leading, spacing: DaybookSpacing.md) {
                        if preview.isRecycledRecord { Text("records.recycled.preview").font(DaybookType.caption) }
                        if preview.isRecycledTask { Text("core.task.recycled.preview").font(DaybookType.caption) }
                        if preview.isFixed {
                            Text("content.preview.fixed").font(DaybookType.caption)
                                .accessibilityIdentifier("content.preview.fixed")
                        }
                        CoreDocumentEditor(editor: preview.document, actions: previewActions(preview), readOnly: true,
                            allowsLocationOpen: !preview.isRecycledTask)
                            .id(BodyLocation.Position.object)
                        backlinkList
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("content.object.preview")
        } else if let hit = workspace.metadataPreview {
            DaybookPage(title: "content.preview", systemImage: "doc.text.magnifyingglass") {
                HStack {
                    Text(hit.title ?? L10n.string("content.untitled", locale: locale)).font(DaybookType.title).textSelection(.enabled)
                    Spacer()
                    closeButton { workspace.metadataPreview == hit }
                }
                Text("content.search.noBody").font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                    .accessibilityIdentifier("content.search.noBody")
                CoreCommandFeedbackText(session: workspace.tasks, alongside: "content.search.noBody")
                backlinkList
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("content.object.preview")
        }
    }

    private func closeButton(whilePresented: @escaping () -> Bool) -> some View {
        let source = workspace.currentTrashInspection
        return Button("content.preview.close") {
            guard whilePresented() else { return }
            if let source { workspace.invokeTrash(.back, input: .init(returnSource: source)) }
            else if workspace.currentTrashInspection == nil { workspace.invokePreviewClose() }
        }
        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
    }

    private func previewActions(_ preview: CoreObjectPreview) -> CoreDocumentEditorActions {
        var actions = workspace.documentActions(preview.document, save: {}, discard: {})
        // 快照内再定位保持原版本；不可得时由服务明确拒绝，不跳到当前头或邻近位置。
        actions.locate = { position in
            workspace.open(.fixed(preview.document.document.version), position: position)
        }
        return actions
    }

    private var backlinkList: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            DaybookDivider()
            DaybookSectionHeader(title: "content.backlinks", icon: "arrow.turn.up.left", count: workspace.backlinks.count)
            if workspace.backlinks.isEmpty {
                DaybookEmptyState(title: "content.backlinks.empty", compact: true, alignment: .leading)
            }
            ForEach(Array(workspace.backlinks.enumerated()), id: \.element) { index, relation in
                Button {
                    workspace.open(.current(relation.source.owner), position: relation.source.position)
                } label: {
                    HStack(alignment: .top, spacing: DaybookSpacing.sm) {
                        Image(systemName: "arrow.turn.up.left").accessibilityHidden(true)
                        Text(backlinkTitle(relation, index: index)).lineLimit(2)
                        Spacer(minLength: DaybookSpacing.sm)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
        }
        .accessibilityIdentifier("content.backlinks")
    }

    private func backlinkTitle(_ relation: RelationRef, index: Int) -> String {
        workspace.referenceDisplayTitle(relation.source.owner) ?? L10n.format("content.backlink.source", locale: locale, index + 1)
    }
}
