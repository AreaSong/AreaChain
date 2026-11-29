import CoreContracts
import CryptoKit
import Domain
import Foundation

/// 版本固定的命名 UUID。全槽键仍是独立事实，存储必须验证它与 UUID 的一一对应。
enum RecurrenceOccurrenceIdentity {
    static func reference(task: ObjectRef, key: TaskRecurrenceSlotKey) -> OccurrenceRef {
        let coordinate: String = switch key.coordinate {
        case .civil(let date): "civil:\(date.year)-\(date.month)-\(date.day)"
        case .elapsed(let ordinal): "elapsed:\(ordinal)"
        }
        let name = ["areachain/task-recurrence-slot/v1", task.library.rawValue.uuidString.lowercased(),
                    task.object.rawValue.uuidString.lowercased(), key.track.rawValue.uuidString.lowercased(), coordinate]
            .joined(separator: "|")
        var bytes = Array(SHA256.hash(data: Data(name.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                             bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return .init(task: task, occurrence: .init(rawValue: id))
    }
}
