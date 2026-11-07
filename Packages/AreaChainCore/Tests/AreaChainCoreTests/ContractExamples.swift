import CoreContracts
import Foundation

enum ContractExamples {
    static let library = LibraryID(rawValue: uuid("00000000-0000-4000-8000-000000000001"))
    static let otherLibrary = LibraryID(rawValue: uuid("00000000-0000-4000-8000-000000000002"))
    static let note = object("00000000-0000-4000-8000-000000000010")
    static let task = object("00000000-0000-4000-8000-000000000011")
    static let resource = object("00000000-0000-4000-8000-000000000012")
    static let revision = ContentRevision(rawValue: uuid("00000000-0000-4000-8000-000000000020"))
    static let nextRevision = ContentRevision(rawValue: uuid("00000000-0000-4000-8000-000000000021"))
    static let request = CommitRequestRef(
        library: library,
        invocation: InvocationID(rawValue: uuid("00000000-0000-4000-8000-000000000030")),
        request: CommitRequestID(rawValue: uuid("00000000-0000-4000-8000-000000000031"))
    )
    static let commit = CommitID(rawValue: uuid("00000000-0000-4000-8000-000000000032"))

    static func object(_ value: String) -> ObjectRef {
        ObjectRef(library: library, object: ObjectID(rawValue: uuid(value)))
    }

    static func uuid(_ value: String) -> UUID {
        // 夹具使用固定字面量，错误应直接暴露，不能随机生成一个期望值来补救。
        UUID(uuidString: value)!
    }
}
