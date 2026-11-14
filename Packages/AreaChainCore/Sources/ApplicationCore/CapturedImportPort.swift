import CoreContracts
import Domain

public struct CapturedImportInput: Equatable, Sendable {
    public let reference: CommitRequestRef
    public let metadata: ResourceMetadata
    public let version: ContentVersionRef
    public let filename: String
    public let mediaType: String
    public let capture: CaptureProvenance
    public init(reference: CommitRequestRef, metadata: ResourceMetadata, version: ContentVersionRef,
                filename: String, mediaType: String, capture: CaptureProvenance) throws {
        guard reference.library == metadata.reference.object.library, metadata.reference.object == version.object,
              !filename.isEmpty, !mediaType.isEmpty else { throw ResourceValidation.invalidMetadata }
        guard metadata.protection == .ordinary else { throw ResourceValidation.unsupportedProtection }
        self.reference = reference; self.metadata = metadata; self.version = version
        self.filename = filename; self.mediaType = mediaType; self.capture = capture
    }
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reference == rhs.reference && lhs.metadata == rhs.metadata && lhs.version == rhs.version && lhs.capture == rhs.capture &&
            lhs.filename.utf8.elementsEqual(rhs.filename.utf8) && lhs.mediaType.utf8.elementsEqual(rhs.mediaType.utf8)
    }
}
public struct CapturedImportSnapshot: Equatable, Sendable {
    public let request: LocalResourceRequest
    /// nil只表示该一致读取没有找到发布回执；不证明字节缺失，也不是当前字节可读性的凭据。
    public let publication: CommitOutcome<ResourceSnapshot>?
    public var reference: CommitRequestRef { request.reference }
    public init(request: LocalResourceRequest, publication: CommitOutcome<ResourceSnapshot>? = nil) throws {
        guard case .create(let value) = request.mutation, value.content.capture != nil,
              request.reference.library == value.metadata.reference.object.library else { throw ResourceValidation.invalidMetadata }
        self.request = request; self.publication = publication
    }
}
public enum CapturedImportPreparation: Equatable, Sendable {
    case prepared(CapturedImportSnapshot)
    case indeterminate(CommitRequestRef)
    case rejected(CommitRejection)
}
public struct CapturedImportPage: Equatable, Sendable {
    public let items: [CapturedImportSnapshot]
    public let next: CommitRequestRef?
    public init(items: [CapturedImportSnapshot], next: CommitRequestRef?) { self.items = items; self.next = next }
}
/// 一次已捕获成果的耐久准备与发布；任何方法都不接捕获器/屏幕目标，不允许恢复变成重拍。
public protocol CapturedImportPort: Sendable {
    /// bytes只在首次初始化采纳；已有journal同input恢复原成果，不读/比较新source。重拍必须新ref/version。
    func prepareCapturedImport(_ input: CapturedImportInput, bytes: any ResourceByteSource) throws -> CapturedImportPreparation
    func readCapturedImport(_ reference: CommitRequestRef) throws -> CapturedImportSnapshot?
    func listCapturedImports(limit: Int, after: CommitRequestRef?) throws -> CapturedImportPage
    func openCapturedImport(_ reference: CommitRequestRef) throws -> ResourceVersionRead
    func publishCapturedImport(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>
    func resolveCapturedImport(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>?
}
