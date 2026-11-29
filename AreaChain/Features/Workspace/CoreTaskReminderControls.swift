import SwiftUI

struct CoreTaskReminderControls: View {
    let session: CoreTaskSession
    let draft: CoreTaskEditDraft
    var navigation: WorkspaceNavigation?
    @Environment(\.locale) private var locale
    @State private var focused = false

    var body: some View {
        @Bindable var entry = draft.reminderDraft
        let ticket = CoreTaskReminderTicket(draft, in: session, navigation: navigation)
        let generation = entry.generation
        let reminders = ticket.snapshot.occurrence.timing.reminders
        VStack(alignment: .leading, spacing: DaybookSpacing.xs) {
            Text("core.task.reminders").font(DaybookType.body)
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
        .disabled(session.hasPendingWrite || draft.isDirty || draft.document.pending != nil)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("core.task.reminders.controls")
    }
}
