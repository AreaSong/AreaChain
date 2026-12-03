import ApplicationCore
import CoreContracts
import Domain
import SwiftUI

struct CoreTagsPage: View {
    let workspace: CoreWorkspaceSession
    @Bindable var tags: CoreTagsSession

    var body: some View {
        DaybookPage(title: "tab.tags") {
            ScrollView {
                VStack(alignment: .leading, spacing: DaybookSpacing.md) {
                    if let subject = workspace.currentTrashInspection?.subject, subject.kind == .tag, let tag = tags.current {
                        Text(verbatim: tag.name).font(DaybookType.headline).textSelection(.enabled)
                            .accessibilityIdentifier("core.tags.recycled.inspection")
                    } else {
                        navigationControls
                        create
                        catalog
                        if let member = tags.memberResult, let result = tags.attached[member.kind], result.member == member {
                            attachedResult(result)
                        } else if let tag = tags.current { details(tag) }
                        if let pending = tags.pending {
                            HStack {
                                control(.resolve, input: .init(reference: pending.request.reference, mount: tags.portGeneration))
                                control(.retry, input: .init(reference: pending.request.reference, mount: tags.portGeneration))
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }.daybookScroll()
        }
        .task(id: tags.portGeneration) {
            if workspace.currentTrashInspection?.subject.kind != .tag, tags.catalog.isEmpty { try? tags.list() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("core.tags.page")
    }

    private var navigationControls: some View {
        HStack {
            CoreDashboardBackButton(workspace: workspace)
            if workspace.canReturnFromTagSearch, let ticket = tags.searchReturn {
                Button("core.tags.backToSearch") {
                    guard tags.searchReturn == ticket else { return }
                    workspace.invokePreviewClose()
                }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier("core.tags.return")
            }
            control(.list, input: .init(recycled: !tags.showsRecycled, mount: tags.portGeneration),
                label: tags.showsRecycled ? "core.tags.active" : "core.tags.recycled")
        }
    }

    private var create: some View {
        HStack {
            let input = CoreTagInput(name: tags.createName, mount: tags.portGeneration)
            CoreTagNameField(text: $tags.createName, identifier: "core.tags.create.name") {
                workspace.invokeTag(.create, input: .init(name: tags.createName, mount: input.mount))
            }
            control(.create, input: input)
        }.disabled(tags.pending != nil)
    }

    private var catalog: some View {
        let mount = tags.portGeneration, recycled = tags.showsRecycled
        return CoreTagCatalogRows(items: tags.catalog, next: tags.nextTag, identifier: "core.tags.select", moreIdentifier: "core.tags.list",
                                  selected: []) { tag in
            workspace.invokeTag(.find, input: .init(tag: tag, mount: mount))
        } more: { cursor in
            workspace.invokeTag(.list, input: .init(more: true, recycled: recycled, cursor: cursor, mount: mount))
        }
    }

    private func details(_ tag: LibraryTag) -> some View {
        let object = tag.reference.object, mount = tags.portGeneration
        return VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
            Text(verbatim: tag.name).font(DaybookType.headline)
            HStack {
                CoreTagNameField(text: Binding(get: {
                    tags.renameNames[object] ?? tag.name
                }, set: { value in
                    if value.utf8.elementsEqual(tag.name.utf8) { tags.renameNames.removeValue(forKey: object) }
                    else { tags.renameNames[object] = value }
                }), identifier: "core.tags.rename.name") {
                    workspace.invokeTag(.rename, input: .init(name: tags.renameNames[object] ?? tag.name, tag: tag, mount: mount))
                }
                control(.rename, input: .init(name: tags.renameNames[object] ?? tag.name, tag: tag, mount: mount))
                control(tag.isRecycled ? .restore : .recycle, input: .init(tag: tag, mount: mount))
            }.disabled(tags.pending != nil)
            if !tag.isRecycled {
                Text("core.tags.members").font(DaybookType.label)
                if tags.shownMembers.isEmpty { Text("core.tags.members.empty").font(DaybookType.caption) }
                ForEach(tags.shownMembers, id: \.relationship.id) { member in
                    let input = CoreTagInput(tag: tag, member: member.relationship.member, observedEdge: member.relationship,
                        mount: mount, display: tags.displayGeneration, memberRevision: member.object,
                        tabGeneration: workspace.navigation.tabGeneration)
                    Button {
                        workspace.invokeTag(.openMember, input: input)
                    } label: {
                        HStack {
                            Text(LocalizedStringKey("core.tags.kind." + member.relationship.member.kind.rawValue))
                            if let title = member.title { Text(verbatim: title) }
                        }.font(DaybookType.body)
                    }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                        .accessibilityIdentifier("core.tags.member")
                }
                if let cursor = tags.selection?.next {
                    control(.find, input: .init(tag: tag, more: true, cursor: cursor, mount: mount), label: "core.tags.more")
                }
            }
        }
    }

    private func attachedResult(_ result: CoreTagsSession.AttachedTags) -> some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            Text("core.tags.assigned").font(DaybookType.label)
            if result.tags.isEmpty { Text("core.tags.empty").font(DaybookType.caption) }
            ForEach(result.edges, id: \.id) { edge in
                if let tag = result.tags.first(where: { $0.reference.object == edge.tag }) {
                    let input = CoreTagInput(tag: tag, member: result.member, observedEdge: edge, mount: tags.portGeneration,
                        display: tags.displayGeneration, tabGeneration: workspace.navigation.tabGeneration)
                    Button {
                        workspace.invokeTag(.find, input: input)
                    } label: { Text(verbatim: tag.name) }
                        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                        .accessibilityIdentifier("core.tags.reverse.open")
                }
            }
            if let cursor = result.next {
                control(.list, input: .init(member: result.member, more: true, cursor: cursor, mount: tags.portGeneration),
                    label: "core.tags.more")
            }
        }
    }

    private func control(_ operation: CoreTagOperation, input: CoreTagInput, label: LocalizedStringKey? = nil) -> some View {
        Button(label ?? LocalizedStringKey("core.tags.action." + operation.rawValue)) {
            workspace.invokeTag(operation, input: input)
        }.buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            .accessibilityIdentifier("core.tags." + operation.rawValue)
    }
}

struct CoreTagCatalogRows: View {
    let items: [LibraryTag]
    let next: TagCursor?
    let identifier: String
    let moreIdentifier: String
    let selected: Set<ObjectRef>
    let choose: (LibraryTag) -> Void
    let more: (TagCursor) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            if items.isEmpty { Text("core.tags.empty").font(DaybookType.caption) }
            ForEach(items, id: \.reference.object) { tag in
                let active = selected.contains(tag.reference.object)
                Button { choose(tag) } label: { Text(verbatim: tag.name) }
                    .buttonStyle(DaybookButtonStyle(active ? .active : .quiet, size: .compact))
                    .accessibilityAddTraits(active ? [.isSelected] : [])
                    .accessibilityIdentifier(identifier)
            }
            if let next {
                Button("core.tags.more") { more(next) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier(moreIdentifier)
            }
        }
    }
}

struct CoreMemberTags: View {
    let workspace: CoreWorkspaceSession
    @Bindable var tags: CoreTagsSession
    let member: TagMemberRef
    private var result: CoreTagsSession.AttachedTags? {
        tags.attached[member.kind].flatMap { $0.member == member ? $0 : nil }
    }
    @State private var issue = false

    var body: some View {
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            Text("tab.tags").font(DaybookType.label)
            if let ticket = workspace.tagMemberReturn, ticket.member == member {
                let back = CoreTagInput(mount: tags.portGeneration, returnTicket: ticket.id, tabGeneration: workspace.navigation.tabGeneration)
                Button("core.tags.action.back") { workspace.invokeTag(.back, input: back) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier("core.tags.back")
            }
            ForEach(result?.edges ?? [], id: \.id) { edge in
                if let tag = result?.tags.first(where: { $0.reference.object == edge.tag }) {
                    HStack {
                        let input = CoreTagInput(tag: tag, member: member, observedEdge: edge, mount: tags.portGeneration,
                            tabGeneration: workspace.navigation.tabGeneration)
                        Button {
                            workspace.invokeTag(.find, input: input)
                        } label: { Text(verbatim: tag.name).font(DaybookType.body) }
                            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                            .accessibilityIdentifier("core.tags.assigned.open")
                        control(tag, edge: edge)
                    }
                }
            }
            if issue { Text("core.tags.unavailable").font(DaybookType.caption) }
            if let next = result?.next {
                let input = CoreTagInput(member: member, more: true, cursor: next, mount: tags.portGeneration)
                Button("core.tags.more") { workspace.invokeTag(.list, input: input) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
            }
            HStack {
                let input = CoreTagInput(name: tags.memberNames[member], member: member, mount: tags.portGeneration)
                CoreTagNameField(text: Binding(get: { tags.memberNames[member] ?? "" }, set: { tags.memberNames[member] = $0 }),
                    identifier: "core.tags.assign.name") {
                    workspace.invokeTag(.assign, input: .init(name: tags.memberNames[member], member: member, mount: input.mount))
                }
                Button("core.tags.action.assign") { workspace.invokeTag(.assign, input: input) }
                    .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                    .accessibilityIdentifier("core.tags.assign")
            }
        }
        .disabled(tags.pending != nil)
        .task(id: tags.updates) { read() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("core.tags.assignment")
    }

    private func control(_ tag: LibraryTag, edge: TagMembership) -> some View {
        let input = CoreTagInput(tag: tag, member: member, observedEdge: edge, mount: tags.portGeneration)
        return DaybookIconButton(systemName: "xmark", label: "core.tags.action.unassign", size: .inline) {
            workspace.invokeTag(.unassign, input: input)
        }.accessibilityIdentifier("core.tags.unassign")
    }

    private func read() {
        do { try tags.listMember(member); issue = false }
        catch { issue = true }
    }

}

private struct CoreTagNameField: View {
    @Environment(\.locale) private var locale
    @Binding var text: String
    let identifier: String
    let submit: () -> Void
    @State private var focused = false

    var body: some View {
        DaybookInputShell(kind: .editor, focused: focused, leading: { EmptyView() }, field: {
            DaybookTextField(text: $text, placeholder: L10n.string("core.tags.name", locale: locale), focus: $focused,
                onSubmit: submit, allowsShiftNewline: false)
        }, trailing: { EmptyView() })
        .accessibilityIdentifier(identifier)
    }
}

extension CoreWorkspaceSession {
    @ViewBuilder func tagControls(for object: ObjectRef, kind: TagMemberKind) -> some View {
        if let tags {
            let member = TagMemberRef(object: object, kind: kind)
            CoreMemberTags(workspace: self, tags: tags, member: member).id(member)
        }
    }
}
