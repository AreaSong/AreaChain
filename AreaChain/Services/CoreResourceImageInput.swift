import ApplicationCore
import CoreGraphics
import CryptoKit
import Foundation

enum CoreResourceImageInputError: Error, Equatable { case invalidSource, corrupt }

/// CoreGraphics只获有界随机读取回调，不给整个文件的Data指针；读取错误在返回页前重抛。
final class CoreResourceImageInputContext: @unchecked Sendable {
    let source: any ResourceByteSource
    let checkCancellation: @Sendable () throws -> Void
    private let lock = NSLock()
    private var failure: (any Error)?
    init(source: any ResourceByteSource, checkCancellation: @escaping @Sendable () throws -> Void) {
        self.source = source; self.checkCancellation = checkCancellation
    }
    func verifyDigest(_ expected: String) throws {
        var hasher = SHA256(), offset = 0
        while offset < source.byteCount {
            try checkCancellation()
            let requested = min(1024 * 1024, source.byteCount - offset)
            let chunk = try source.read(offset: offset, maximumByteCount: requested)
            guard !chunk.isEmpty, chunk.count <= requested else { throw CoreResourceImageInputError.corrupt }
            hasher.update(data: chunk); offset += chunk.count
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expected else { throw CoreResourceImageInputError.invalidSource }
        try check()
    }
    func provider() throws -> CGDataProvider {
        let pointer = Unmanaged.passRetained(self).toOpaque()
        var callbacks = CGDataProviderDirectCallbacks(version: 0, getBytePointer: nil, releaseBytePointer: nil,
            getBytesAtPosition: { info, buffer, position, count in
                guard let info else { return 0 }
                return Unmanaged<CoreResourceImageInputContext>.fromOpaque(info).takeUnretainedValue().read(buffer, position: position, count: count)
            }, releaseInfo: { info in
                if let info { Unmanaged<CoreResourceImageInputContext>.fromOpaque(info).release() }
            })
        guard let provider = CGDataProvider(directInfo: pointer, size: off_t(source.byteCount), callbacks: &callbacks) else {
            Unmanaged<CoreResourceImageInputContext>.fromOpaque(pointer).release(); throw CoreResourceImageInputError.corrupt
        }
        return provider
    }
    private func read(_ buffer: UnsafeMutableRawPointer, position: off_t, count: Int) -> Int {
        do {
            try checkCancellation()
            guard count >= 0, position >= 0, position <= source.byteCount else { throw CoreResourceImageInputError.invalidSource }
            let available = min(count, source.byteCount - Int(position))
            var copied = 0
            while copied < available {
                try checkCancellation()
                let requested = min(1024 * 1024, available - copied)
                let chunk = try source.read(offset: Int(position) + copied, maximumByteCount: requested)
                guard !chunk.isEmpty, chunk.count <= requested else { throw CoreResourceImageInputError.corrupt }
                chunk.copyBytes(to: buffer.advanced(by: copied).assumingMemoryBound(to: UInt8.self), count: chunk.count)
                copied += chunk.count
            }
            return copied
        } catch {
            lock.lock(); if failure == nil { failure = error }; lock.unlock(); return 0
        }
    }
    func check() throws {
        try checkCancellation()
        lock.lock(); let error = failure; lock.unlock()
        if let error { throw error }
        guard try source.read(offset: source.byteCount, maximumByteCount: 1).isEmpty else { throw CoreResourceImageInputError.corrupt }
    }
}
