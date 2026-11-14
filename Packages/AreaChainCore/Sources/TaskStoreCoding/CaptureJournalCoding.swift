import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum CaptureJournalCoding {
    package static func encode(_ value: CapturedImportInput) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(StoredCapturedInput(value))
    }
    package static func input(from data: Data) throws -> CapturedImportInput {
        let value = try StoreCoding.decode(StoredCapturedInput.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
}

struct StoredCaptureProvenance: Codable {
    let mode: String
    let captured: Double
    let width: Int, height: Int
    let pieces: [StoredCapturePiece]
    let outputScale: Double?
    init(_ value: CaptureProvenance) {
        mode = value.mode.rawValue; captured = value.capturedAt.value.timeIntervalSinceReferenceDate
        width = value.pixelWidth; height = value.pixelHeight; pieces = value.pieces.map(StoredCapturePiece.init)
        outputScale = value.outputPixelsPerPoint
    }
    func value() throws -> CaptureProvenance {
        guard let mode = CaptureMode(rawValue: mode) else { throw ResourceValidation.invalidMetadata }
        return try .init(mode: mode, capturedAt: Instant(Date(timeIntervalSinceReferenceDate: captured)),
            pixelWidth: width, pixelHeight: height, pieces: pieces.map { try $0.value() }, outputPixelsPerPoint: outputScale)
    }
}
struct StoredCapturePiece: Codable {
    let kind: String, space: String
    let nativeID: UInt64?
    let source: [Double], output: [Double], transform: [Double]
    let scaleX: Double?, scaleY: Double?
    init(_ value: CapturePiece) {
        kind = value.source.kind.rawValue; nativeID = value.source.nativeID; space = value.coordinateSpace.rawValue
        source = [value.sourceRect.x, value.sourceRect.y, value.sourceRect.width, value.sourceRect.height]
        output = [value.outputRect.x, value.outputRect.y, value.outputRect.width, value.outputRect.height]
        let matrix = value.sourceToOutput; transform = [matrix.a, matrix.b, matrix.c, matrix.d, matrix.tx, matrix.ty]
        scaleX = value.sourceScaleX; scaleY = value.sourceScaleY
    }
    func value() throws -> CapturePiece {
        guard let kind = CaptureSourceKind(rawValue: kind), let space = CaptureCoordinateSpace(rawValue: space),
              source.count == 4, output.count == 4, transform.count == 6 else { throw ResourceValidation.invalidMetadata }
        return try .init(source: .init(kind: kind, nativeID: nativeID), coordinateSpace: space,
            sourceRect: .init(x: source[0], y: source[1], width: source[2], height: source[3]),
            sourceToOutput: .init(a: transform[0], b: transform[1], c: transform[2], d: transform[3], tx: transform[4], ty: transform[5]),
            outputRect: .init(x: output[0], y: output[1], width: output[2], height: output[3]), sourceScaleX: scaleX, sourceScaleY: scaleY)
    }
}
private struct StoredCapturedInput: Codable {
    let library: String, invocation: String, request: String
    let metadata: Data
    let object: String, version: String, filename: String, mediaType: String
    let capture: StoredCaptureProvenance
    init(_ value: CapturedImportInput) throws {
        library = value.reference.library.rawValue.uuidString; invocation = value.reference.invocation.rawValue.uuidString
        request = value.reference.request.rawValue.uuidString; metadata = try ResourceSnapshotCoding.encode(value.metadata)
        object = value.version.object.object.rawValue.uuidString; version = value.version.contentRevision.rawValue.uuidString
        filename = value.filename; mediaType = value.mediaType; capture = StoredCaptureProvenance(value.capture)
    }
    func value() throws -> CapturedImportInput {
        let library = try LibraryID(rawValue: StoreCoding.uuid(library))
        return try .init(reference: .init(library: library, invocation: .init(rawValue: StoreCoding.uuid(invocation)),
            request: .init(rawValue: StoreCoding.uuid(request))), metadata: ResourceSnapshotCoding.metadata(from: metadata),
            version: .init(object: .init(library: library, object: .init(rawValue: StoreCoding.uuid(object))),
                contentRevision: .init(rawValue: StoreCoding.uuid(version))), filename: filename, mediaType: mediaType, capture: capture.value())
    }
}
