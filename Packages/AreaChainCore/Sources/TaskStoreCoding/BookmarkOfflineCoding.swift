import ApplicationCore
import CoreContracts
import Domain
import Foundation

package enum BookmarkOfflineCoding {
    package static func encode(_ value: BookmarkOfflineIntent) throws -> Data { try canonical(StoredOfflineIntent(value)) }
    package static func encode(_ value: BookmarkOfflinePreparation) throws -> Data { try canonical(StoredOfflinePreparation(value)) }
    package static func encode(_ value: BookmarkOfflineSnapshot) throws -> Data { try canonical(StoredOfflineSnapshot(value)) }

    package static func intent(_ data: Data) throws -> BookmarkOfflineIntent {
        let value = try StoreCoding.decode(StoredOfflineIntent.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func preparation(_ data: Data) throws -> BookmarkOfflinePreparation {
        let value = try StoreCoding.decode(StoredOfflinePreparation.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    package static func snapshot(_ data: Data) throws -> BookmarkOfflineSnapshot {
        let value = try StoreCoding.decode(StoredOfflineSnapshot.self, from: data).value()
        guard try encode(value) == data else { throw TaskPersistenceError.corruptRecord }
        return value
    }

    private static func canonical<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

private struct StoredOfflineIntent: Codable {
    let format: Int, library: String, invocation: String, request: String, version: String
    let bookmark: Data

    init(_ value: BookmarkOfflineIntent) throws {
        format = 1
        library = value.request.library.rawValue.uuidString
        invocation = value.request.invocation.rawValue.uuidString
        request = value.request.request.rawValue.uuidString
        version = value.version.contentRevision.rawValue.uuidString
        bookmark = try BookmarkSnapshotCoding.encode(value.source)
    }

    func value() throws -> BookmarkOfflineIntent {
        guard format == 1 else { throw TaskPersistenceError.corruptRecord }
        let source = try BookmarkSnapshotCoding.snapshot(from: bookmark)
        return try .init(request: .init(library: .init(validating: library), invocation: .init(validating: invocation),
            request: .init(validating: request)), source: source,
            version: .init(object: source.reference.object, contentRevision: .init(validating: version)))
    }
}

private struct StoredOfflinePreparation: Codable {
    let intent: StoredOfflineIntent
    let snapshot: StoredOfflineSnapshot
    let assets: [Data]

    init(_ value: BookmarkOfflinePreparation) throws {
        intent = try .init(value.intent)
        snapshot = .init(value.snapshot)
        assets = try value.assets.map(ResourceSnapshotCoding.encode)
    }

    func value() throws -> BookmarkOfflinePreparation {
        try .init(intent: intent.value(), snapshot: snapshot.value(), assets: assets.map(ResourceSnapshotCoding.request(from:)))
    }
}

private struct StoredOfflineSnapshot: Codable {
    let format: Int, sourceRevision: String, originalURL: String, finalURL: String
    let capturedAt: Double
    let document: StoredDocument
    let images: [StoredOfflineImage]
    let omittedInteractiveContent: Bool

    init(_ value: BookmarkOfflineSnapshot) {
        format = 1
        sourceRevision = value.source.revision.rawValue.uuidString
        originalURL = value.originalURL
        finalURL = value.finalURL
        capturedAt = value.capturedAt.value.timeIntervalSinceReferenceDate
        document = .init(value.document)
        images = value.images.map(StoredOfflineImage.init)
        omittedInteractiveContent = value.omittedInteractiveContent
    }

    func value() throws -> BookmarkOfflineSnapshot {
        guard format == 1 else { throw TaskPersistenceError.corruptRecord }
        let body = try document.value()
        return try .init(source: .init(object: body.owner.object, revision: .init(validating: sourceRevision)),
            originalURL: originalURL, finalURL: finalURL, capturedAt: Instant(Date(timeIntervalSinceReferenceDate: capturedAt)),
            document: body, images: images.map { try $0.value(library: body.owner.object.library) },
            omittedInteractiveContent: omittedInteractiveContent)
    }
}

private struct StoredOfflineImage: Codable {
    let block: String, alt: String
    let source: String?, finalURL: String?, object: String?, version: String?, missing: String?

    init(_ value: BookmarkOfflineImage) {
        block = value.block.rawValue.uuidString
        alt = value.alt
        source = value.source
        finalURL = value.finalURL
        switch value.outcome {
        case .retained(let ref):
            object = ref.object.object.rawValue.uuidString
            version = ref.contentRevision.rawValue.uuidString
            missing = nil
        case .omitted(let reason):
            object = nil
            version = nil
            missing = reason.rawValue
        }
    }

    func value(library: LibraryID) throws -> BookmarkOfflineImage {
        let outcome: BookmarkOfflineImage.Outcome
        if let object, let version, missing == nil {
            outcome = try .retained(.init(object: .init(library: library, object: .init(validating: object)), contentRevision: .init(validating: version)))
        } else if let missing, let reason = BookmarkImageOmission(rawValue: missing), object == nil, version == nil {
            outcome = .omitted(reason)
        } else { throw TaskPersistenceError.corruptRecord }
        return try .init(block: .init(validating: block), source: source, finalURL: finalURL, alt: alt, outcome: outcome)
    }
}
