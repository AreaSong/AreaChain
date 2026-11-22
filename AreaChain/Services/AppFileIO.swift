import Darwin
import Foundation

/// 低层文件原语。调用方先确定合法根和目标范围，再持目录描述符操作。
enum AppFileIO {
    enum Failure: Error { case unavailable, writeFailed }

    static func openDirectory(_ url: URL, onFailure: (String, Int) -> Void = { _, _ in }) throws -> Int32 {
        guard url.isFileURL, url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path else {
            throw Failure.unavailable
        }
        // 沙盒只需逐段搜索祖先，受管叶目录才持可同步的读 FD。
        var descriptor = Darwin.open("/", O_SEARCH | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { onFailure("open-root", -1); throw Failure.unavailable }
        do {
            let parts = Array(url.standardizedFileURL.pathComponents.dropFirst())
            for (index, part) in parts.enumerated() {
                let access = index == parts.count - 1 ? O_RDONLY | O_DIRECTORY : O_SEARCH
                let next = openat(descriptor, part, access | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else {
                    onFailure("openat-directory", index); throw Failure.unavailable
                }
                Darwin.close(descriptor); descriptor = next
            }
            return descriptor
        } catch { Darwin.close(descriptor); throw error }
    }

    static func writeAll(_ data: Data, into descriptor: Int32) throws {
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var written = 0
            while written < buffer.count {
                let result = Darwin.write(descriptor, base.advanced(by: written), buffer.count - written)
                if result < 0, errno == EINTR { continue }
                guard result > 0 else { throw Failure.writeFailed }
                written += result
            }
        }
    }
}
