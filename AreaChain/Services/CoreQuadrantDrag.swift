import ApplicationCore
import Domain
import Foundation
import UniformTypeIdentifiers

struct CoreQuadrantDrag {
    static let type = UTType(exportedAs: "com.areachain.core-quadrant-occurrence", conformingTo: .data)
    let token = UUID()
    let source: CorePlanBrowseSource
    let mount: UUID
    let row: TaskRecurrencePlanItem
    var claim: UUID?

    var bytes: Data { Data(token.uuidString.utf8) }
}

extension CoreWorkspaceSession {
    func beginQuadrantDrag(_ row: TaskRecurrencePlanItem, source: CorePlanBrowseSource, mount: UUID) -> CoreQuadrantDrag? {
        guard quadrantAvailable, tasks.documentEditingAvailable, quadrantSource == source,
              tasks.quadrant.item(row.reference) == row, !tasks.hasPendingWrite else { return nil }
        guard tasks.quadrantDrag == nil else { return nil }
        let drag = CoreQuadrantDrag(source: source, mount: mount, row: row)
        tasks.quadrantDrag = drag
        return drag
    }

    func endQuadrantDrag(_ token: UUID) {
        guard let drag = tasks.quadrantDrag, drag.token == token, drag.claim == nil else { return }
        tasks.quadrantDrag = nil
    }

    func retireQuadrantDrag(mount: UUID) {
        if tasks.quadrantDrag?.mount == mount { tasks.quadrantDrag = nil }
    }

    func receiveQuadrantDrop(_ providers: [NSItemProvider], priority: TaskPriority, source: CorePlanBrowseSource, mount: UUID) -> Bool {
        guard providers.count == 1, let provider = providers.first, quadrantSource == source,
              tasks.quadrant.isCurrentPage, var drag = tasks.quadrantDrag, drag.source == source, drag.mount == mount, drag.claim == nil,
              provider.hasItemConformingToTypeIdentifier(CoreQuadrantDrag.type.identifier) else { return false }
        let claim = UUID()
        drag.claim = claim; tasks.quadrantDrag = drag
        _ = provider.loadDataRepresentation(forTypeIdentifier: CoreQuadrantDrag.type.identifier) { [weak self] data, _ in
            Task { @MainActor in self?.finishQuadrantDrop(claim, data: data, priority: priority, source: source, mount: mount) }
        }
        return true
    }

    private func finishQuadrantDrop(_ claim: UUID, data: Data?, priority: TaskPriority, source: CorePlanBrowseSource, mount: UUID) {
        guard let drag = tasks.quadrantDrag, drag.claim == claim, drag.mount == mount else { return }
        // 同一个原生拖放即使被提供者重复回调，也只能提交一次定义操作。
        tasks.quadrantDrag = nil
        guard quadrantSource == source, data?.count == 36, data == drag.bytes,
              drag.source == source, tasks.quadrant.item(drag.row.reference) == drag.row else { return }
        invokeQuadrant(.move, input: .init(item: drag.row, priority: priority, source: source))
    }
}
