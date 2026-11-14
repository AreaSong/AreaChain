import ApplicationCore
import CoreContracts
import Darwin
import Dispatch
import Domain
import Foundation
import LocalData
import XCTest

final class ResourceReaderFIFOTests: XCTestCase {
    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var error: Error?
        func save(_ value: Error) { lock.lock(); error = value; lock.unlock() }
        func read() -> Error? { lock.lock(); defer { lock.unlock() }; return error }
    }
    func testManagedFIFOWithoutWriterIsRejectedWithoutBlockingTheStore() throws {
        try checkFIFO(entry: 0)
    }
    func testLegacyResourceReadRejectsFIFOWithoutBlocking() throws { try checkFIFO(entry: 1) }
    func testStageSidecarFIFOIsRejectedWithoutBlockingCommit() throws { try checkFIFO(entry: 2) }
    private func checkFIFO(entry: Int) throws {
        let fixture = try TaskStoreExamples(), store = try fixture.open(); defer { try? store.close() }
        let (request, resource) = try ResourceExamples.stage(store)
        if entry != 2 { _ = try store.commitResource(request) }
        let path = entry == 2 ? ResourceExamples.bytesRoot(fixture).appendingPathComponent(
            "stage-" + request.reference.invocation.rawValue.uuidString + "-" + request.reference.request.rawValue.uuidString) :
            ResourceExamples.blob(fixture, resource.content)
        try FileManager.default.removeItem(at: path)
        guard mkfifo(path.path, 0o600) == 0 else { return XCTFail("合成FIFO创建失败") }
        let done = DispatchSemaphore(value: 0), outcome = Outcome()
        DispatchQueue.global().async {
            defer { done.signal() }
            do {
                if entry == 0 { _ = try store.openResourceVersion(resource.content.reference) }
                else if entry == 1 { _ = try store.openResource(.current(resource.metadata.reference.object)) }
                else { _ = try store.commitResource(request) }
            }
            catch { outcome.save(error) }
        }
        let prompt = done.wait(timeout: .now() + 1)
        var rescue: Int32 = -1
        if prompt != .success {
            // 仅给本测试FIFO建立writer解除旧阻塞，等worker退出后再关库，不把全局timeout当通过。
            rescue = Darwin.open(path.path, O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            XCTAssertGreaterThanOrEqual(rescue, 0)
            XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        }
        if rescue >= 0 { _ = Darwin.close(rescue) }
        XCTAssertEqual(prompt, .success)
        XCTAssertNotNil(outcome.read())
        XCTAssertEqual(try store.readResource(resource.metadata.reference.object), entry == 2 ? nil : resource)
    }
}
