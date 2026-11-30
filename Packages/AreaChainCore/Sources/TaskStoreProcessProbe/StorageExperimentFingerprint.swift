#if os(macOS)
import CryptoKit
import Foundation
import TaskStoreCoding

struct StorageCorpusFingerprint {
    let digest: SHA256.Digest
    let encodedBytes: Int

    init(_ item: StorageCorpusItem) throws {
        var values = [try TaskSnapshotCoding.encode(item.document)]
        if let task = item.task { values.append(try TaskSnapshotCoding.encode(task)) }
        if let occurrence = item.occurrence { values.append(try TaskSnapshotCoding.encode(occurrence)) }
        try self.init(canonicalJSON: values)
    }

    init(canonicalJSON values: [Data], asset: Data? = nil) throws {
        var hash = SHA256()
        var bytes = 0
        for value in values {
            bytes += value.count
            let object = try JSONSerialization.jsonObject(with: value)
            // 仅指纹按键排序；存储 codec 的原字节和 UTF8 字面不在这里重写。
            let canonical = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed])
            hash.update(data: Data("\(canonical.count):".utf8))
            hash.update(data: canonical)
        }
        if let asset {
            hash.update(data: Data("asset:\(asset.count):".utf8))
            hash.update(data: asset)
            bytes += asset.count
        }
        digest = hash.finalize()
        encodedBytes = bytes
    }

    var hex: String { digest.map { String(format: "%02x", $0) }.joined() }
    func matches(_ other: Self) -> Bool { digest == other.digest && encodedBytes == other.encodedBytes }
}

struct StorageCorpusDigest {
    private var hash = SHA256()
    mutating func append(_ fingerprint: StorageCorpusFingerprint) { hash.update(data: Data(fingerprint.digest)) }
    var hex: String { hash.finalize().map { String(format: "%02x", $0) }.joined() }
}
#endif
