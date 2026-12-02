import ApplicationCore
import CoreContracts
import CryptoKit
import Domain
import Foundation
import Observation

enum CoreResourceDeliveryTarget: Equatable, Sendable {
    case file(String)
    case pasteboard(change: Int, reference: Bool)
}

/// 外部效果可注入；真正装配只使用已验证的自有目录与命名板。
@MainActor struct CoreResourceDeliveryEffects {
    var changeCount: () -> Int
    var write: (UUID, CoreResourceDeliveryTarget, CoreResourceDeliveryPayload) async throws -> CoreResourceDeliveryReceipt
    var resolve: (UUID, CoreResourceDeliveryTarget, CoreResourceDeliveryPayload) async throws -> CoreResourceDeliveryReceipt?
    init(changeCount: @escaping () -> Int,
         write: @escaping (UUID, CoreResourceDeliveryTarget, CoreResourceDeliveryPayload) async throws -> CoreResourceDeliveryReceipt,
         resolve: @escaping (UUID, CoreResourceDeliveryTarget, CoreResourceDeliveryPayload) async throws -> CoreResourceDeliveryReceipt?) {
        self.changeCount = changeCount; self.write = write; self.resolve = resolve
    }
    init(files: CoreResourceDeliveryFiles, pasteboard: CoreResourceDeliveryPasteboard) {
        changeCount = { pasteboard.changeCount }
        write = { id, target, payload in
            switch target {
            case .file(let name):
                let task = Task.detached { try files.write(id, name: name, payload: payload) }
                return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            case .pasteboard(let change, let reference):
                return try await pasteboard.write(id, payload: payload, expectedChange: change, text: reference)
            }
        }
        resolve = { id, target, payload in
            switch target {
            case .file(let name): return try await Task.detached { try files.resolve(id, name: name, payload: payload) }.value
            case .pasteboard: return try pasteboard.resolve(id)
            }
        }
    }
}

enum CoreResourceDeliveryStatus: String { case preparing, delivered, failed, uncertain, cancelled, conflicted, abandoned }
struct CoreDocumentTableSource: Equatable, Sendable {
    let owner: DocumentOwner
    let version: ContentVersionRef
    let block: BodyBlockID
}
enum CoreDeliverySource: Equatable, Sendable {
    case resource(ContentVersionRef), documentTable(CoreDocumentTableSource)
}
struct CoreResourceDeliveryItem: Identifiable {
    let id: UUID
    let origin: CoreDeliverySource
    var source: ContentVersionRef? { if case .resource(let value) = origin { value } else { nil } }
    var tableSource: CoreDocumentTableSource? { if case .documentTable(let value) = origin { value } else { nil } }
    let target: CoreResourceDeliveryTarget
    var status: CoreResourceDeliveryStatus
    var receipt: CoreResourceDeliveryReceipt?
    var mediaType: String?
    var pixelSize: ImagePixelSize?
    var encoding: ImageOutputEncoding?
}

/// 原始fixed读取或冻结编辑定义只准备一次；未知效果恢复从原载荷核对，不再读current或新草稿。
@MainActor @Observable final class CoreResourceDeliverySession {
    let library: LibraryID
    private var resources: any ResourcePersistencePort
    private let buffer: CoreCommandBuffer
    private let effects: CoreResourceDeliveryEffects
    private let budget: CoreImageRenderBudget
    private let renderer: @Sendable (ImageEditDefinition, ResourceVersionRead, CoreImageRenderBudget) throws -> CoreImageEditOutput
    private var prepared: [UUID: CoreResourceDeliveryPayload] = [:]
    private var commands: [UUID: CoreCommandSubmission] = [:]
    private(set) var isRetired = false
    private var unconfirmed: Set<UUID> = []
    private(set) var items: [CoreResourceDeliveryItem] = []
    private(set) var messageKey = "image.delivery.ready" { didSet { onFeedback?(messageKey) } }
    @ObservationIgnored var onFeedback: ((String) -> Void)?
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    private(set) var activeRequest: UUID?
    var isBusy: Bool { work != nil }
    var canClose: Bool { !isBusy && unconfirmed.isEmpty }

    func hasUnsettledDelivery(from object: ObjectRef) -> Bool {
        items.contains { item in
            let origin = item.source?.object ?? item.tableSource?.owner.object
            return origin == object && (item.id == activeRequest || unconfirmed.contains(item.id))
        }
    }

    init(resources: any ResourcePersistencePort, library: LibraryID, commandBuffer: CoreCommandBuffer,
         effects: CoreResourceDeliveryEffects, budget: CoreImageRenderBudget = .init(maximumPixels: 24_000_000, maximumDimension: 12000),
         renderer: @escaping @Sendable (ImageEditDefinition, ResourceVersionRead, CoreImageRenderBudget) throws -> CoreImageEditOutput = {
             try CoreImageEditRenderer().render($0, input: $1, budget: $2)
         }) {
        self.resources = resources; self.library = library; buffer = commandBuffer; self.effects = effects
        self.budget = budget; self.renderer = renderer
    }
    func retire() {
        isRetired = true
        prepared.removeAll()
        commands.removeAll()
    }

    func replaceResources(_ resources: any ResourcePersistencePort) { self.resources = resources }
    nonisolated static func referenceText(_ source: ContentVersionRef) -> String {
        "/resource open id:\(source.object.library.rawValue)/\(source.object.object.rawValue) --version \(source.contentRevision.rawValue)"
    }
    @discardableResult func begin(source: ContentVersionRef, definition: ImageEditDefinition? = nil,
                                 encoding: ImageOutputEncoding = .png, filename: String? = nil, reference: Bool = false,
                                 command: CoreCommandSubmission? = nil, expected: ResourceLifecycleWitness? = nil) throws -> UUID {
        guard !isRetired, !isBusy, source.object.library == library, definition == nil || definition?.source == source,
              !reference || (definition == nil && filename == nil) else { throw CoreResourceDeliveryFailure.invalidInput }
        let resources = self.resources, renderer = self.renderer, budget = self.budget
        let witness = try expected ?? resources.activeLifecycle(for: source.object)
        guard witness.object == source.object else { throw CoreResourceDeliveryFailure.invalidInput }
        try resources.requireActiveLifecycle(witness)
        let target: CoreResourceDeliveryTarget = filename.map { .file($0) } ?? .pasteboard(change: effects.changeCount(), reference: reference)
        return try start(.resource(source), target: target, encoding: definition == nil ? nil : encoding, command: command) {
            let verify: @Sendable () throws -> Void = { try resources.requireActiveLifecycle(witness) }
            try verify()
            let input = try resources.openResourceVersion(source)
            try verify()
            guard input.content.reference == source, input.source.byteCount == input.content.byteCount else {
                throw CoreResourceDeliveryFailure.integrity
            }
            if reference {
                return (Self.payload(Data(Self.referenceText(source).utf8), mediaType: "text/plain", verify: verify), nil)
            }
            if let definition {
                let rendered = try renderer(definition, input, budget)
                let encoded = try CoreImageEditEncoder().encode(rendered, format: encoding)
                return (Self.payload(encoded.bytes, mediaType: encoded.mediaType, verify: verify), encoded.pixelSize)
            }
            return (.init(source: input.source, byteCount: input.content.byteCount, digest: input.content.digest,
                mediaType: input.content.mediaType, verifyLifecycle: verify), nil)
        }
    }

    @discardableResult func beginTable(_ source: CoreDocumentTableSource, table: DocumentTable, filename: String,
                                      command: CoreCommandSubmission?) throws -> UUID {
        guard source.owner.object.library == library, source.version.object == source.owner.object,
              filename.lowercased().hasSuffix(".csv") else { throw CoreResourceDeliveryFailure.invalidInput }
        try CoreResourceDeliveryFiles.validateName(filename)
        return try start(.documentTable(source), target: .file(filename), encoding: nil, command: command) {
            (try Self.payload(DocumentTableCSV.encode(table), mediaType: "text/csv"), nil)
        }
    }

    private func start(_ origin: CoreDeliverySource, target: CoreResourceDeliveryTarget, encoding: ImageOutputEncoding?,
                       command: CoreCommandSubmission?,
                       prepare: @escaping @Sendable () throws -> (CoreResourceDeliveryPayload, ImagePixelSize?)) throws -> UUID {
        guard !isRetired, !isBusy else { throw CoreResourceDeliveryFailure.invalidInput }
        let id = UUID()
        guard !items.contains(where: { unconfirmed.contains($0.id) && Self.sameDestination($0.target, target) }) else {
            throw CoreResourceDeliveryFailure.uncertain
        }
        items.append(.init(id: id, origin: origin, target: target, status: .preparing, encoding: encoding))
        commands[id] = command; activeRequest = id
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil; self.activeRequest = nil }
            do {
                let prepare = Task.detached(operation: prepare)
                let (payload, size) = try await withTaskCancellationHandler { try await prepare.value } onCancel: { prepare.cancel() }
                try Task.checkCancellation()
                self.prepared[id] = payload
                self.update(id) { $0.mediaType = payload.mediaType; $0.pixelSize = size }
                try await self.publish(id, target: target, payload: payload)
            } catch { self.failed(id, error) }
        }
        messageKey = "image.delivery.processing"
        return id
    }
    func recover(_ id: UUID, retry: Bool, command: CoreCommandSubmission? = nil) throws {
        guard !isRetired, !isBusy, let item = items.first(where: { $0.id == id }),
              item.status != .conflicted, item.status != .abandoned, let payload = prepared[id] else {
            throw CoreResourceDeliveryFailure.invalidInput
        }
        activeRequest = id
        work = Task { [weak self] in
            guard let self else { return }; defer { self.work = nil; self.activeRequest = nil }
            do {
                if let receipt = try await self.effects.resolve(id, item.target, payload) {
                    try self.complete(id, receipt, target: item.target, payload: payload)
                }
                else if retry { try await self.publish(id, target: item.target, payload: payload) }
                else {
                    let status: CoreResourceDeliveryStatus = self.unconfirmed.contains(id) ? .uncertain : .failed
                    self.update(id) { $0.status = status }; self.messageKey = "image.delivery." + status.rawValue
                }
                if self.items.first(where: { $0.id == id })?.status == .delivered, let command { self.buffer.acknowledge(command) }
            } catch { self.failed(id, error) }
        }
        messageKey = "image.delivery.processing"
    }
    func cancel() { work?.cancel() }
    func abandonConflict(_ id: UUID) throws {
        guard !isRetired, !isBusy, items.contains(where: { $0.id == id && $0.status == .conflicted }) else { throw CoreResourceDeliveryFailure.invalidInput }
        // 只停止本机重试；原效果仍未确认，不清目标、不补偿，也不丢本会话的冻结事实。
        unconfirmed.remove(id); update(id) { $0.status = .abandoned }; messageKey = "image.delivery.abandoned"
    }
    private func publish(_ id: UUID, target: CoreResourceDeliveryTarget, payload: CoreResourceDeliveryPayload) async throws {
        try Task.checkCancellation()
        try payload.verifyLifecycle()
        try complete(id, await effects.write(id, target, payload), target: target, payload: payload)
    }
    private func complete(_ id: UUID, _ receipt: CoreResourceDeliveryReceipt, target: CoreResourceDeliveryTarget,
                          payload: CoreResourceDeliveryPayload) throws {
        if case .file(let name) = target, receipt.destination != name || receipt.byteCount != payload.byteCount || receipt.digest != payload.digest {
            throw CoreResourceDeliveryFailure.uncertain
        }
        unconfirmed.remove(id)
        update(id) { $0.status = .delivered; $0.receipt = receipt }
        messageKey = "image.delivery.delivered"
        if let command = commands[id] { buffer.acknowledge(command) }
    }
    private func failed(_ id: UUID, _ error: Error) {
        if (error as? CoreResourceDeliveryFailure) == .uncertain { unconfirmed.insert(id) }
        // 停止一次探测不等于撤销外部效果；旧未知事实只能由正面回执解除。
        let status: CoreResourceDeliveryStatus
        if (error as? CoreResourceDeliveryFailure) == .changed || (error as? CoreResourceDeliveryFailure) == .existingFile {
            status = .conflicted
        } else { status = unconfirmed.contains(id) ? .uncertain : (error is CancellationError ? .cancelled : .failed) }
        update(id) { $0.status = status }
        if error as? DocumentTableCSVError == .byteLimit || error as? DocumentTableCSVError == .shapeLimit {
            messageKey = "content.table.csv.limit"
        } else { messageKey = "image.delivery." + status.rawValue }
    }
    private func update(_ id: UUID, _ mutate: (inout CoreResourceDeliveryItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }; mutate(&items[index])
    }
    nonisolated private static func payload(_ bytes: Data, mediaType: String,
                                           verify: @escaping @Sendable () throws -> Void = {}) -> CoreResourceDeliveryPayload {
        .init(source: CoreResourceDeliveryData(data: bytes), byteCount: bytes.count,
            digest: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), mediaType: mediaType, verifyLifecycle: verify)
    }
    nonisolated private static func sameDestination(_ lhs: CoreResourceDeliveryTarget, _ rhs: CoreResourceDeliveryTarget) -> Bool {
        switch (lhs, rhs) {
        case (.file(let first), .file(let second)): first == second
        case (.pasteboard, .pasteboard): true
        default: false
        }
    }
}
