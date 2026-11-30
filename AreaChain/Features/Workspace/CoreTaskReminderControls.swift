import ApplicationCore
import SwiftUI

struct CoreTaskReminderControls: View {
    private enum Subject {
        case detail(CoreTaskEditDraft)
        case range(TaskRecurrencePlanItem)
    }
    let session: CoreTaskSession
    private let subject: Subject
    var navigation: WorkspaceNavigation?
    @Environment(\.locale) private var locale
    @State private var focused = false

    init(session: CoreTaskSession, draft: CoreTaskEditDraft, navigation: WorkspaceNavigation? = nil) {
        self.session = session; subject = .detail(draft); self.navigation = navigation
    }

    init(session: CoreTaskSession, item: TaskRecurrencePlanItem, navigation: WorkspaceNavigation?) {
        self.session = session; subject = .range(item); self.navigation = navigation
    }

    var body: some View {
        let ticket = reminderTicket()
        @Bindable var entry = session.reminderDraft(for: ticket.reference, showing: ticket.presentation)
        let generation = entry.generation
        let reminders = ticket.reminders
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            if case .detail = subject { Text("core.task.reminders").font(DaybookType.body) }
            Text("core.task.reminders.deliveryOff")
                .font(DaybookType.caption)
                .foregroundStyle(DaybookPalette.text.secondary)
            ForEach(reminders.indices, id: \.self) { index in
                HStack {
                    Text(verbatim: CoreTaskTimingDisplay.reminder(reminders[index], locale: locale)).font(DaybookType.caption)
                    Button("core.task.reminders.remove") { session.changeReminders(.remove(index: index), from: ticket) }
                        .accessibilityIdentifier("core.task.reminders.remove.\(index)")
                }
            }
            HStack(spacing: DaybookSpacing.sm) {
                DaybookInputShell(kind: .editor, focused: focused, leading: { EmptyView() }, field: {
                    DaybookTextField(text: $entry.text, placeholder: "2026-11-01T01:30:00-04:00", focus: $focused,
                        onSubmit: { session.changeReminders(.add(generation: entry.generation), from: ticket) }, allowsShiftNewline: false)
                        .accessibilityLabel(Text("core.task.reminders.absoluteTime"))
                        .accessibilityIdentifier("core.task.reminders.input")
                }, trailing: { EmptyView() })
                Button("core.task.reminders.add") { session.changeReminders(.add(generation: generation), from: ticket) }
                    .disabled(entry.text.isEmpty)
                    .accessibilityIdentifier("core.task.reminders.add")
                if !reminders.isEmpty {
                    Button("core.task.reminders.clear") { session.changeReminders(.clear, from: ticket) }
                        .accessibilityIdentifier("core.task.reminders.clear")
                }
            }
        }
        .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
        .disabled(entry.lifecycleHeld || ticket.input(in: session) == nil)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("core.task.reminders.controls")
    }

    private func reminderTicket() -> CoreTaskReminderTicket {
        switch subject {
        case .detail(let draft): .detail(.init(draft, in: session, navigation: navigation))
        case .range(let item): .range(.init(item, in: session, navigation: navigation))
        }
    }
}

struct CoreTaskRangeReminderDisclosure: View {
    let session: CoreTaskSession
    let item: TaskRecurrencePlanItem
    let navigation: WorkspaceNavigation?
    @State private var expanded = false

    var body: some View {
        DisclosureGroup("core.task.reminders", isExpanded: $expanded) {
            if expanded { CoreTaskReminderControls(session: session, item: item, navigation: navigation) }
        }
        .accessibilityIdentifier("core.task.recurrence.reminders")
    }
}

struct CoreDetachedReminderDrafts: View {
    let session: CoreTaskSession
    let navigation: WorkspaceNavigation?
    @Environment(\.locale) private var locale

    var body: some View {
        let references = session.detachedReminderDrafts
        if !references.isEmpty {
            VStack(alignment: .leading, spacing: DaybookSpacing.sm) {
                DaybookSectionHeader(title: "core.task.reminders.detachedDrafts", icon: "bell")
                ForEach(references, id: \.self) { reference in
                    if let draft = session.reminderDrafts[reference] {
                        let ticket = CoreTaskReminderDiscardTicket(reference: reference, draft: draft, session: session,
                            navigation: navigation, mustBeDetached: true)
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
                                if let source = draft.presentation {
                                    Text(source.title).font(DaybookType.body)
                                    if let plan = CoreTaskTimingDisplay.plan(source.plan, locale: locale) {
                                        Text(verbatim: plan).font(DaybookType.caption).foregroundStyle(DaybookPalette.text.secondary)
                                    }
                                }
                                Text(verbatim: draft.text).font(DaybookType.caption).textSelection(.enabled)
                            }
                            Spacer()
                            Button("core.task.draft-discard") {
                                session.invoke(.draftDiscard, input: .init(reminderDiscard: ticket))
                            }
                            .buttonStyle(DaybookButtonStyle(.quiet, size: .compact))
                            .accessibilityIdentifier("core.task.reminders.detachedDiscard")
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("core.task.reminders.detachedDrafts")
        }
    }
}
