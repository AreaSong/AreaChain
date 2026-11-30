import CoreContracts
import Domain

public struct ImageJPEGEncoding: Equatable, Sendable {
    public let quality: Double
    public let background: ImageRGBA8
    public init(quality: Double, background: ImageRGBA8) throws {
        guard quality.isFinite, (0...1).contains(quality), background.alpha == 255 else {
            throw ResourceValidation.invalidMetadata
        }
        self.quality = quality; self.background = background
    }
}
public enum ImageOutputEncoding: Equatable, Sendable {
    case png
    case jpeg(ImageJPEGEncoding)
    /// 仅格式名，不是完整编码身份；JPEG必须另有质量和背景。
    public var rawValue: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpeg"
        }
    }
    public var fileExtension: String { rawValue }
    public var mediaType: String {
        switch self {
        case .png: "image/png"
        case .jpeg: "image/jpeg"
        }
    }
    /// 裸JPEG名称不能推导用户尚未提供的有损参数。
    public init?(rawValue: String) {
        guard rawValue == "png" else { return nil }; self = .png
    }
}
public struct ImageRenderEvidence: Equatable, Sendable {
    public let originalOrientation: UInt32
    public let workingPixelFormat: String
    public let actualFontPostScriptNames: [String]
    public let rendererIdentifier: String
    public let rendererRevision: Int
    public init(originalOrientation: UInt32, workingPixelFormat: String, actualFontPostScriptNames: [String],
                rendererIdentifier: String, rendererRevision: Int) throws {
        guard (1...8).contains(originalOrientation), workingPixelFormat == "sRGB8-premultiplied-RGBA",
              actualFontPostScriptNames.allSatisfy({ !$0.isEmpty }), !rendererIdentifier.isEmpty, rendererRevision > 0 else {
            throw ResourceValidation.invalidMetadata
        }
        self.originalOrientation = originalOrientation; self.workingPixelFormat = workingPixelFormat
        self.actualFontPostScriptNames = actualFontPostScriptNames; self.rendererIdentifier = rendererIdentifier; self.rendererRevision = rendererRevision
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.originalOrientation == rhs.originalOrientation && lhs.rendererRevision == rhs.rendererRevision &&
            lhs.workingPixelFormat.utf8.elementsEqual(rhs.workingPixelFormat.utf8) && lhs.rendererIdentifier.utf8.elementsEqual(rhs.rendererIdentifier.utf8) &&
            lhs.actualFontPostScriptNames.count == rhs.actualFontPostScriptNames.count &&
            zip(lhs.actualFontPostScriptNames, rhs.actualFontPostScriptNames).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
    }
}
public enum ImageEditTarget: Equatable, Sendable {
    case updateExisting(baseline: ResourceSnapshot, metadata: ResourceMetadata, version: ContentVersionRef)
    case createCopy(metadata: ResourceMetadata, version: ContentVersionRef)
    public var metadata: ResourceMetadata {
        switch self {
        case .updateExisting(_, let value, _), .createCopy(let value, _): value
        }
    }
    public var version: ContentVersionRef {
        switch self {
        case .updateExisting(_, _, let value), .createCopy(_, let value): value
        }
    }
}
public struct ImageEditPreparationInput: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let definition: ImageEditDefinition
    public let encoding: ImageOutputEncoding
    public let target: ImageEditTarget
    public let filename: String
    public let renderEvidence: ImageRenderEvidence
    public let draftStamp: ImageEditDraftStamp?
    public let sourceLifecycleRevision: ObjectRevision?
    public init(reference: CommitRequestRef, definition: ImageEditDefinition, encoding: ImageOutputEncoding,
                target: ImageEditTarget, filename: String, renderEvidence: ImageRenderEvidence,
                draftStamp: ImageEditDraftStamp? = nil, sourceLifecycleRevision: ObjectRevision? = nil) throws {
        if let draftStamp {
            guard draftStamp.reference.library == reference.library else { throw ResourceValidation.invalidMetadata }
            _ = try ImageEditDefinition(source: definition.source, originalSize: definition.originalSize,
                operations: draftStamp.previousSavepoint.operations)
        }
        let object = target.metadata.reference.object
        guard reference.library == definition.source.object.library, object.library == reference.library,
              target.version.object == object, !filename.isEmpty else { throw ResourceValidation.invalidMetadata }
        guard target.metadata.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
        switch target {
        case .updateExisting(let baseline, let metadata, let version):
            guard baseline.metadata.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
            guard baseline.metadata.reference.object == object, definition.source.object == object,
                  metadata.createdAt == baseline.metadata.createdAt, metadata.reference.revision != baseline.metadata.reference.revision,
                  version != baseline.content.reference, version != definition.source else { throw ResourceValidation.invalidMetadata }
        case .createCopy:
            guard object != definition.source.object else { throw ResourceValidation.invalidMetadata }
        }
        self.reference = reference; self.definition = definition; self.encoding = encoding
        self.target = target; self.filename = filename; self.renderEvidence = renderEvidence; self.draftStamp = draftStamp
        self.sourceLifecycleRevision = sourceLifecycleRevision
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.definition == rhs.definition && lhs.encoding == rhs.encoding &&
            lhs.target == rhs.target && lhs.filename.utf8.elementsEqual(rhs.filename.utf8) &&
            lhs.renderEvidence == rhs.renderEvidence && lhs.draftStamp == rhs.draftStamp &&
            lhs.sourceLifecycleRevision == rhs.sourceLifecycleRevision
    }
}
public struct ImageEditSnapshot: Equatable, Sendable {
    public let input: ImageEditPreparationInput
    public let request: LocalResourceRequest
    /// 发布事实不证明当前源/输出字节可读；nil只表示没有已记录发布回执。
    public let publication: CommitOutcome<ResourceSnapshot>?
    public var reference: CommitRequestRef { input.reference }
    public init(input: ImageEditPreparationInput, request: LocalResourceRequest, publication: CommitOutcome<ResourceSnapshot>? = nil) throws {
        let content: ResourceContentVersion
        switch request.mutation {
        case .create(let value): content = value.content
        case .edit(let value): content = value.content
        case .setRecycled: throw ResourceValidation.invalidMetadata
        }
        guard try ImageEditPreparation.request(input, content: content) == request else { throw ResourceValidation.invalidMetadata }
        if let publication {
            let expected = try ImageEditPreparation.output(input, content: content)
            switch publication {
            case .committed(let receipt), .alreadyCommitted(let receipt):
                guard receipt.request == input.reference, receipt.output == expected else { throw ResourceValidation.invalidMetadata }
            case .noChange: throw ResourceValidation.invalidMetadata
            case .indeterminate(let reference): guard reference == input.reference else { throw ResourceValidation.invalidMetadata }
            case .rejected: break
            }
        }
        self.input = input; self.request = request; self.publication = publication
    }
}
public enum ImageEditPreparation: Equatable, Sendable {
    case prepared(ImageEditSnapshot)
    case indeterminate(CommitRequestRef)
    case rejected(CommitRejection)

    package static func request(_ input: ImageEditPreparationInput, content: ResourceContentVersion) throws -> LocalResourceRequest {
        guard content.reference == input.target.version, content.capture == nil,
              content.filename.utf8.elementsEqual(input.filename.utf8), content.mediaType == input.encoding.mediaType else {
            throw ResourceValidation.invalidVersion
        }
        let mutation: LocalResourceMutation
        switch input.target {
        case .createCopy(let metadata, _): mutation = try .create(.init(metadata: metadata, content: content))
        case .updateExisting(let baseline, let metadata, _):
            mutation = .edit(.init(metadata: metadata, expectedRevision: baseline.metadata.reference.revision, content: content))
            _ = try ResourcePreparation.apply(mutation, current: baseline)
        }
        return .init(reference: input.reference, mutation: mutation)
    }
    package static func output(_ input: ImageEditPreparationInput, content: ResourceContentVersion) throws -> ResourceSnapshot {
        try .init(metadata: input.target.metadata, content: content)
    }
}
public struct ImageEditPage: Equatable, Sendable {
    public let items: [ImageEditSnapshot]
    public let next: CommitRequestRef?
    public init(items: [ImageEditSnapshot], next: CommitRequestRef?) { self.items = items; self.next = next }
}
/// 只恢复已经编码并耐久准备的成果；不实现尚未准备的编辑草稿、渲染器或访问授权。
public protocol ImageEditPersistencePort: Sendable {
    /// 首次采纳bytes；同完整input重入不读替代source、不重新render。新意图必须新ref/version。
    func prepareImageEdit(_ input: ImageEditPreparationInput, bytes: any ResourceByteSource) throws -> ImageEditPreparation
    func readImageEdit(_ reference: CommitRequestRef) throws -> ImageEditSnapshot?
    /// 按不可变输出版本直接追源，不沿current或pending列表猜测来源；已发布journal保留。
    func readImageEditOutput(_ output: ContentVersionRef) throws -> ImageEditSnapshot?
    func listImageEdits(limit: Int, after: CommitRequestRef?) throws -> ImageEditPage
    func openImageEditOutput(_ reference: CommitRequestRef) throws -> ResourceVersionRead
    func publishImageEdit(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>
    func resolveImageEdit(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>?
}
