import AppKit
import CoreContracts
import Domain
import SwiftUI

struct CorePlanClockObservation: ViewModifier {
    let tasks: CoreTaskSession
    var nextChange: Instant?
    var boundaryDelay: (() throws -> TimeInterval)?
    var boundaryKey: String?
    let observe: (Bool) -> Void
    @State private var wake = UUID()

    func body(content: Content) -> some View {
        content
            .task(id: wake) { await waitForBoundary() }
            .onChange(of: boundaryKey) { _, _ in wake = UUID() }
            .onChange(of: nextChange) { _, _ in wake = UUID() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in signal(force: true) }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in signal() }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in signal() }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in signal() }
            .onChange(of: tasks.documentPortGeneration) { _, _ in signal() }
    }

    private func waitForBoundary() async {
        while !Task.isCancelled, tasks.documentEditingAvailable {
            observe(false)
            guard let day = try? (boundaryDelay ?? tasks.today.timeUntilNextDay)() else { return }
            let next = nextChange.map { $0.value.timeIntervalSince(tasks.today.clock()) } ?? day
            do { try await Task.sleep(for: .seconds(max(0.01, min(day, next)))) } catch { return }
        }
    }

    private func signal(force: Bool = false) {
        observe(force)
        // 端口退役后也推进任务标识，以取消仍在等待的边界计时。
        wake = UUID()
    }
}
