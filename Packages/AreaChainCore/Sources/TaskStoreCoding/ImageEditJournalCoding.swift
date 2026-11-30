import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum ImageEditJournalCoding {
    package static func encode(_ value: ImageEditPreparationInput) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(StoredImageInput(value))
    }
    package static func input(from data: Data) throws -> ImageEditPreparationInput {
        let value = try StoreCoding.decode(StoredImageInput.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }; return value
    }
}
private struct StoredImageInput: Codable {
    let library: String, invocation: String, request: String
    let definition: StoredImagePlan
    let draft: StoredImageDraftStamp?
    let jpeg: StoredJPEGEncoding?
    let encoding: String, target: StoredImageTarget, filename: String
    let sourceLifecycle: String?
    let orientation: UInt32, workingPixels: String, fonts: [String], renderer: String, rendererRevision: Int
    init(_ input: ImageEditPreparationInput) throws {
        let evidence = input.renderEvidence
        definition = StoredImagePlan(input.definition); draft = input.draftStamp.map { StoredImageDraftStamp($0) }
        library = input.reference.library.rawValue.uuidString; invocation = input.reference.invocation.rawValue.uuidString
        request = input.reference.request.rawValue.uuidString
        encoding = input.encoding.rawValue
        if case .jpeg(let options) = input.encoding { jpeg = StoredJPEGEncoding(options) } else { jpeg = nil }
        target = try StoredImageTarget(input.target); filename = input.filename
        sourceLifecycle = input.sourceLifecycleRevision?.rawValue.uuidString
        orientation = evidence.originalOrientation; workingPixels = evidence.workingPixelFormat
        fonts = evidence.actualFontPostScriptNames; renderer = evidence.rendererIdentifier; rendererRevision = evidence.rendererRevision
    }
    func value() throws -> ImageEditPreparationInput {
        let library = try LibraryID(rawValue: StoreCoding.uuid(library))
        let definition = try definition.value()
        let format: ImageOutputEncoding
        switch (encoding, jpeg) {
        case ("png", nil): format = .png
        case ("jpeg", .some(let options)): format = try .jpeg(options.value())
        default: throw TaskPersistenceError.corruptRecord
        }
        return try .init(reference: .init(library: library, invocation: .init(rawValue: StoreCoding.uuid(invocation)),
            request: .init(rawValue: StoreCoding.uuid(request))), definition: definition, encoding: format, target: target.value(), filename: filename,
            renderEvidence: .init(originalOrientation: orientation, workingPixelFormat: workingPixels, actualFontPostScriptNames: fonts,
                rendererIdentifier: renderer, rendererRevision: rendererRevision), draftStamp: draft?.value(),
                sourceLifecycleRevision: sourceLifecycle.map { .init(rawValue: try StoreCoding.uuid($0)) })
    }
}
private struct StoredJPEGEncoding: Codable {
    let quality: Double
    let background: [UInt8]
    init(_ value: ImageJPEGEncoding) {
        quality = value.quality; background = [value.background.red, value.background.green, value.background.blue]
    }
    func value() throws -> ImageJPEGEncoding {
        guard background.count == 3 else { throw TaskPersistenceError.corruptRecord }
        return try .init(quality: quality, background: .init(red: background[0], green: background[1], blue: background[2], alpha: 255))
    }
}
private struct StoredImageTarget: Codable {
    let kind: String
    let baseline: Data?
    let metadata: Data
    let library: String, object: String, version: String
    init(_ value: ImageEditTarget) throws {
        metadata = try ResourceSnapshotCoding.encode(value.metadata)
        library = value.version.object.library.rawValue.uuidString; object = value.version.object.object.rawValue.uuidString
        version = value.version.contentRevision.rawValue.uuidString
        switch value {
        case .updateExisting(let old, _, _): kind = "updateExisting"; baseline = try ResourceSnapshotCoding.encode(old)
        case .createCopy: kind = "createCopy"; baseline = nil
        }
    }
    func value() throws -> ImageEditTarget {
        let metadata = try ResourceSnapshotCoding.metadata(from: metadata)
        let version = try ContentVersionRef(object: StoreCoding.object(library: library, object: object),
            contentRevision: .init(rawValue: StoreCoding.uuid(version)))
        if kind == "updateExisting", let baseline {
            return try .updateExisting(baseline: ResourceSnapshotCoding.snapshot(from: baseline), metadata: metadata, version: version)
        }
        guard kind == "createCopy", baseline == nil else { throw TaskPersistenceError.corruptRecord }
        return .createCopy(metadata: metadata, version: version)
    }
}
struct StoredImageOperation: Codable {
    let kind: String
    var rect: [Int]?
    var text: String?
    var font: String?
    var fontSize: Double?
    var color: [UInt8]?
    var start: [Double]?
    var end: [Double]?
    var stroke: Double?
    var headLength: Double?
    var headWidth: Double?
    init(_ value: ImageEditOperation) {
        switch value {
        case .crop(let value): kind = "crop"; rect = Self.rect(value)
        case .rotateClockwise90: kind = "rotateClockwise90"
        case .redact(let value): kind = "redact"; rect = Self.rect(value.rect); color = [value.red, value.green, value.blue]
        case .text(let value):
            kind = "text"; rect = Self.rect(value.rect); text = value.text; font = value.fontPostScriptName; fontSize = value.fontSize
            color = Self.color(value.color)
        case .arrow(let value):
            kind = "arrow"; start = [value.start.x, value.start.y]; end = [value.end.x, value.end.y]
            stroke = value.strokeWidth; headLength = value.headLength; headWidth = value.headWidth; color = Self.color(value.color)
        }
    }
    func value() throws -> ImageEditOperation {
        switch kind {
        case "crop": return try .crop(decodedRect())
        case "rotateClockwise90": return .rotateClockwise90
        case "redact":
            guard let color, color.count == 3 else { throw TaskPersistenceError.corruptRecord }
            return try .redact(.init(rect: decodedRect(), red: color[0], green: color[1], blue: color[2]))
        case "text":
            guard let text, let font, let fontSize else { throw TaskPersistenceError.corruptRecord }
            return try .text(.init(text: text, rect: decodedRect(), fontPostScriptName: font, fontSize: fontSize, color: decodedColor()))
        case "arrow":
            guard let start, start.count == 2, let end, end.count == 2, let stroke, let headLength, let headWidth else {
                throw TaskPersistenceError.corruptRecord
            }
            return try .arrow(.init(start: .init(x: start[0], y: start[1]), end: .init(x: end[0], y: end[1]),
                strokeWidth: stroke, headLength: headLength, headWidth: headWidth, color: decodedColor()))
        default: throw TaskPersistenceError.corruptRecord
        }
    }
    private static func rect(_ value: ImagePixelRect) -> [Int] { [value.x, value.y, value.width, value.height] }
    private static func color(_ value: ImageRGBA8) -> [UInt8] { [value.red, value.green, value.blue, value.alpha] }
    private func decodedRect() throws -> ImagePixelRect {
        guard let rect, rect.count == 4 else { throw TaskPersistenceError.corruptRecord }
        return try .init(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
    }
    private func decodedColor() throws -> ImageRGBA8 {
        guard let color, color.count == 4 else { throw TaskPersistenceError.corruptRecord }
        return .init(red: color[0], green: color[1], blue: color[2], alpha: color[3])
    }
}
