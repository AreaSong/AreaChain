import AppKit
import SwiftUI

struct ShortcutRecorder: View {
    let action: ShortcutAction
    var binding: () -> ShortcutBinding
    var record: () -> ((ShortcutChord, NSEvent) -> Void)?
    var reset: (() -> Void)?
    var disable: (() -> Void)?
    var titleKey: String? = nil
    var helpKey: String? = nil
    var windowScoped = false
    var recordingAvailable = true

    @Environment(\.locale) private var locale
    @State private var listening = false
    @State private var monitor: Any?
    @State private var window: NSWindow?
    @State private var recordingID: UUID?
    @State private var cancellationObservers: [NSObjectProtocol] = []

    init(action: ShortcutAction, store: ShortcutStore) {
        self.init(action: action, binding: { store.binding(for: action) },
            record: { { chord, _ in store.assign(chord, to: action) } }, reset: { store.reset(action) })
    }

    init(action: ShortcutAction, binding: @escaping () -> ShortcutBinding, record: @escaping () -> ((ShortcutChord, NSEvent) -> Void)?,
         reset: (() -> Void)?, disable: (() -> Void)? = nil, titleKey: String? = nil, helpKey: String? = nil, windowScoped: Bool = false,
         recordingAvailable: Bool = true) {
        self.action = action; self.binding = binding; self.record = record; self.reset = reset; self.disable = disable
        self.titleKey = titleKey; self.helpKey = helpKey; self.windowScoped = windowScoped; self.recordingAvailable = recordingAvailable
    }

    var body: some View {
        let binding = binding()
        let help = LocalizedStringKey(helpKey ?? action.helpKey)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(titleKey ?? action.titleKey))
                    Text(help)
                        .font(DaybookType.subtitle)
                        .foregroundStyle(DaybookPalette.text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if let reset, binding.chord != action.defaultChord || (binding.chord.isBindable && !binding.isArmed) {
                    Button("shortcut.reset", action: reset)
                        .buttonStyle(DaybookButtonStyle(.subtle))
                }
                if let disable {
                    Button("shortcut.search.setting.disable", action: disable)
                        .buttonStyle(DaybookButtonStyle(.subtle))
                }
                Button {
                    startListening()
                } label: {
                    if listening {
                        Text("hotkey.listen")
                    } else if binding.chord.isUnset {
                        Text(unsetLabel)
                    } else {
                        Text(verbatim: label(for: binding))
                    }
                }
                .buttonStyle(DaybookButtonStyle(listening ? .active : .quiet))
                .help(help)
                .background {
                    if windowScoped { SyntaxViewAnchor("syntax.shortcut.record." + action.rawValue) }
                }
                .accessibilityIdentifier("shortcut.record.\(action.rawValue)")
                .disabled(!recordingAvailable)
            }
            if !windowScoped, binding.chord.isBindable, !binding.isArmed {
                Text("hotkey.registration.failed")
                    .font(DaybookType.subtitle)
                    .foregroundStyle(DaybookPalette.text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background {
            if windowScoped {
                KeyWindowHost(onResolve: {
                    if window !== $0 { stopListening(); window = $0 }
                }, observesWindowMoves: true)
            }
        }
        .onDisappear(perform: stopListening)
    }

    private var unsetLabel: LocalizedStringKey {
        if !windowScoped { return "shortcut.unset" }
        return recordingAvailable ? "shortcut.search.setting.disabled" : "shortcut.search.setting.unavailable"
    }

    private func label(for binding: ShortcutBinding) -> String {
        let name = binding.chord.displayName(locale: locale)
        return binding.isArmed ? name : L10n.format("hotkey.paste.disabled", locale: locale, name)
    }

    private func startListening() {
        guard !listening, !windowScoped || window?.isKeyWindow == true, let accept = record() else { return }
        if windowScoped, let window, let editor = window.firstResponder as? NSTextView {
            guard !DaybookTextEditing.isProtected(editor), window.makeFirstResponder(nil) else { return }
        }
        let recordingWindow = window
        if windowScoped, let panel = recordingWindow as? WorkspacePanelWindow { observeCancellation(in: panel) }
        listening = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if windowScoped {
                guard let recordingWindow, window === recordingWindow,
                      recordingWindow.isKeyWindow, event.window === recordingWindow else { stopListening(); return event }
                if let editor = recordingWindow.firstResponder as? NSTextView, editor.isEditable { stopListening(); return event }
            }
            if event.keyCode == UInt16(ShortcutKey.escape) {
                stopListening()
                return nil
            }
            if let chord = ShortcutChord.captured(from: event) {
                stopListening()
                accept(chord, event)
            }
            return nil
        }
    }

    private func observeCancellation(in panel: WorkspacePanelWindow) {
        panel.ordinaryShortcutRecording?.cancel()
        let id = UUID()
        recordingID = id
        panel.ordinaryShortcutRecording = (id, stopListening)
        let center = NotificationCenter.default
        cancellationObservers = [
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { _ in
                MainActor.assumeIsolated { stopListening() }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main) { _ in
                MainActor.assumeIsolated { stopListening() }
            },
        ]
    }

    private func stopListening() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        for observer in cancellationObservers { NotificationCenter.default.removeObserver(observer) }
        cancellationObservers = []
        if let recordingID, let panel = window as? WorkspacePanelWindow, panel.ordinaryShortcutRecording?.id == recordingID {
            panel.ordinaryShortcutRecording = nil
        }
        recordingID = nil
        listening = false
    }
}
