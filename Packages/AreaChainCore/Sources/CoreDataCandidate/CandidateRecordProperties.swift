import CoreData
import Foundation

// 唯一约束的合并过程会直接读取属性访问器；各实体需独立受管类，不能靠通用 KVC 类跨实体解析。
@objc(AreaChainCandidateScopeRecord)
final class CandidateScopeRecord: CandidateRecord {
    @NSManaged var key: String
    @NSManaged var library: String
    @NSManaged var format: Int16
    @NSManaged var tasks: Set<CandidateTaskRecord>
    @NSManaged var objects: Set<CandidateRootRecord>
    @NSManaged var documents: Set<CandidateDocumentRecord>
}

@objc(AreaChainCandidateRootRecord)
final class CandidateRootRecord: CandidateRecord {
    @NSManaged var library: String
    @NSManaged var object: String
    @NSManaged var kind: String
    @NSManaged var scope: CandidateScopeRecord?
    @NSManaged var tasks: Set<CandidateTaskRecord>
    @NSManaged var documents: Set<CandidateDocumentRecord>
}

@objc(AreaChainCandidateTaskRecord)
final class CandidateTaskRecord: CandidateRecord {
    @NSManaged var library: String
    @NSManaged var object: String
    @NSManaged var revision: String
    @NSManaged var payload: Data
    @NSManaged var scope: CandidateScopeRecord?
    @NSManaged var root: CandidateRootRecord?
    @NSManaged var occurrences: Set<CandidateOccurrenceRecord>
    @NSManaged var descriptions: Set<CandidateDocumentRecord>
}

@objc(AreaChainCandidateOccurrenceRecord)
final class CandidateOccurrenceRecord: CandidateRecord {
    @NSManaged var library: String
    @NSManaged var task: String
    @NSManaged var occurrence: String
    @NSManaged var revision: String
    @NSManaged var payload: Data
    @NSManaged var parent: CandidateTaskRecord?
}

@objc(AreaChainCandidateDocumentRecord)
final class CandidateDocumentRecord: CandidateRecord {
    @NSManaged var library: String
    @NSManaged var object: String
    @NSManaged var kind: String
    @NSManaged var revision: String
    @NSManaged var payload: Data
    @NSManaged var scope: CandidateScopeRecord?
    @NSManaged var root: CandidateRootRecord?
    @NSManaged var taskParent: CandidateTaskRecord?
}
