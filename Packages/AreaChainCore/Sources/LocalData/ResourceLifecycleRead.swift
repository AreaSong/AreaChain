import ApplicationCore
import CoreContracts
import Domain
import Foundation

/// 同一 FD 的完整性和库中的访问资格各自核对，不能用其中一项代替另一项。
struct LifecycleResourceSource: ResourceByteSource {
    let source: any ResourceByteSource
    let verify: @Sendable () throws -> Void

    var byteCount: Int { source.byteCount }

    func read(offset: Int, maximumByteCount: Int) throws -> Data {
        try verify()
        let chunk = try source.read(offset: offset, maximumByteCount: maximumByteCount)
        try verify()
        return chunk
    }
}

extension TemporaryTaskStore {
    public func readResource(_ reference: ObjectRef) throws -> ResourceSnapshot? {
        try validate(reference)
        return try readResourceScope { db, _ in try activeResource(reference, in: db) }
    }
    public func readResourceTarget(_ lookup: ResourceTargetLookup) throws -> ResourceSnapshot {
        try readResourceScope { db, _ in try resourceTarget(lookup, in: db) }
    }
    public func listResources(limit: Int, after: ObjectID? = nil) throws -> ResourcePage {
        try readResourceScope { db, _ in try resourcePage(limit: limit, after: after, in: db) }
    }
}

extension TemporaryTaskStore: ResourceRecyclingPort {
    public func readRecycledResourceTarget(_ lookup: ResourceTargetLookup) throws -> ResourceSnapshot {
        try readResourceScope { db, _ in try resourceTarget(lookup, recycled: true, in: db) }
    }
    public func listRecycledResources(limit: Int, after: ObjectID?) throws -> ResourcePage {
        try readResourceScope { db, _ in try resourcePage(limit: limit, after: after, recycled: true, in: db) }
    }
    public func inspectRecycledResource(_ expected: ObjectRevisionRef, version: ContentVersionRef?) throws -> ResourceRead {
        try validate(expected.object)
        guard version.map({ $0.object == expected.object }) ?? true else { throw ResourceValidation.invalidVersion }
        return try readResourceScope { db, bytes in
            guard let value = try resource(expected.object, in: db), value.metadata.isRecycled, value.metadata.reference == expected else {
                throw ResourceValidation.unavailableLifecycle
            }
            return try resourceRead(value, reference: version.map(ContentReference.fixed) ?? .current(expected.object), bytes: bytes, in: db)
        }
    }
}

extension TemporaryTaskStore: CapturedImportPort {
    public func prepareCapturedImport(_ input: CapturedImportInput, bytes: any ResourceByteSource) throws -> CapturedImportPreparation {
        try imageEditStore.prepareCapture(input, source: bytes)
    }
    public func readCapturedImport(_ reference: CommitRequestRef) throws -> CapturedImportSnapshot? { try imageEditStore.readCapture(reference) }
    public func listCapturedImports(limit: Int, after: CommitRequestRef? = nil) throws -> CapturedImportPage {
        try imageEditStore.capturePage(limit: limit, after: after)
    }
    public func openCapturedImport(_ reference: CommitRequestRef) throws -> ResourceVersionRead { try imageEditStore.open(reference, purpose: "capture") }
    public func publishCapturedImport(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot> {
        guard let saved = try imageEditStore.readCapture(reference) else { throw ResourceValidation.missingBytes }
        if let publication = saved.publication { return publication }; return try commitResource(saved.request)
    }
    public func resolveCapturedImport(_ reference: CommitRequestRef) throws -> CommitOutcome<ResourceSnapshot>? {
        try imageEditStore.resolve(reference, purpose: "capture")
    }
}
