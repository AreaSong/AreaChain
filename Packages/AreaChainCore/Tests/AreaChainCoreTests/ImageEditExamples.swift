import ApplicationCore
import CoreContracts
import Domain
import Foundation
import LocalData
import XCTest

enum ImageEditExamples {
    // 包层只验证字节/元数据和事务；PNG真实解码与像素对应由App的合成图集成例验证。
    static func source(_ store: TemporaryTaskStore, index: Int = 0) throws -> ResourceSnapshot {
        let object = DomainExamples.numberedObject(60_000 + index)
        let reference = RecordPersistenceExamples.request(DomainExamples.scope.library)
        let content = try store.stageResource(.init(request: reference, version: .init(object: object, contentRevision: .fresh()),
            filename: "fixed-source.png", mediaType: "image/png", data: Data("own encoded input \(index)".utf8)))
        let time = try DomainExamples.instant(10)
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: "Fixed input", notes: "own input",
            createdAt: time, modifiedAt: time)
        return try ResourceExamples.output(store.commitResource(.init(reference: reference, mutation: .create(.init(metadata: metadata, content: content)))))
    }
    static func input(_ source: ResourceSnapshot, copy: Bool = true, index: Int = 0) throws -> ImageEditPreparationInput {
        let object = copy ? DomainExamples.numberedObject(70_000 + index) : source.metadata.reference.object
        let time = try DomainExamples.instant(20)
        let metadata = try ResourceMetadata(reference: .init(object: object, revision: .fresh()), name: "Output \(index)", notes: "rendered image",
            createdAt: copy ? time : source.metadata.createdAt, modifiedAt: time,
            lifecycleRevision: copy ? nil : source.metadata.lifecycleRevision)
        let version = ContentVersionRef(object: object, contentRevision: .fresh())
        let target: ImageEditTarget = copy ? .createCopy(metadata: metadata, version: version) :
            .updateExisting(baseline: source, metadata: metadata, version: version)
        let definition = try ImageEditDefinition(source: source.content.reference, originalSize: .init(width: 4, height: 3),
            operations: [.rotateClockwise90, .redact(.init(rect: .init(x: 0, y: 0, width: 1, height: 1), red: 0, green: 0, blue: 0))])
        return try .init(reference: RecordPersistenceExamples.request(DomainExamples.scope.library), definition: definition,
            encoding: .png, target: target, filename: "edited.png", renderEvidence: evidence(), sourceLifecycleRevision: source.metadata.lifecycleRevision)
    }
    static func evidence() throws -> ImageRenderEvidence {
        try .init(originalOrientation: 1, workingPixelFormat: "sRGB8-premultiplied-RGBA", actualFontPostScriptNames: [],
            rendererIdentifier: "synthetic-port-contract", rendererRevision: 1)
    }
    static func prepared(_ result: ImageEditPreparation) throws -> ImageEditSnapshot {
        guard case .prepared(let snapshot) = result else { XCTFail("Missing durable image output"); throw TaskPersistenceError.unavailable }
        return snapshot
    }
    static func content(_ snapshot: ImageEditSnapshot) -> ResourceContentVersion {
        snapshot.request.mutation.proposedContent!
    }
    final class Source: ResourceByteSource, @unchecked Sendable {
        let data: Data
        private let poison: Bool
        private let lock = NSLock()
        private var count = 0
        var reads: Int { lock.lock(); defer { lock.unlock() }; return count }
        var byteCount: Int { data.count }
        init(_ text: String = "own encoded output", poison: Bool = false) { data = Data(text.utf8); self.poison = poison }
        func read(offset: Int, maximumByteCount: Int) throws -> Data {
            lock.lock(); count += 1; lock.unlock()
            guard !poison else { throw ResourceValidation.missingBytes }
            guard offset >= 0, offset <= data.count, maximumByteCount > 0 else { throw ResourceValidation.invalidVersion }
            return data.subdata(in: offset..<(offset + min(maximumByteCount, data.count - offset)))
        }
    }
}
