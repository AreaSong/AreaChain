import ApplicationCore
import CoreContracts
import Domain
import Foundation

/// 日期与时刻在首次prepare读取一次，LocalRecordRequest在重试时原值重用。
enum CoreRecordDates {
    static func day(_ text: String, defaultAt date: Date?, calendar: Calendar) throws -> CivilDate {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let value: String
        if text.isEmpty, let date { value = DayKey.from(date, calendar: gregorian) }
        else { value = text }
        return try explicitDay(value)
    }

    static func explicitDay(_ value: String) throws -> CivilDate {
        guard DayKey.isCanonicalDay(value) else { throw DomainValidation.invalidDate }
        let fields = value.split(separator: "-").compactMap { Int($0) }
        return try CivilDate(year: fields[0], month: fields[1], day: fields[2])
    }

    static func key(_ day: CivilDate) -> String { String(format: "%04d-%02d-%02d", day.year, day.month, day.day) }
}

@MainActor enum CoreRecordRequests {
    static func create(_ draft: CoreRecordCreateDraft, submission: CoreDocumentSubmission,
                       at now: Date, calendar: Calendar, protection: RecordProtection = .ordinary) throws -> LocalRecordMutation {
        guard protection == .ordinary else { throw RecordValidation.unsupportedProtection }
        let instant = try Instant(now)
        let day = try CoreRecordDates.day(draft.dayText, defaultAt: now, calendar: calendar)
        let document = try submission.baseline.applying(submission.edits, context: submission.context).document
        let metadata = RecordMetadata(reference: .init(object: document.owner.object, revision: .fresh()),
            title: draft.title, day: day, createdAt: instant, modifiedAt: instant, protection: protection)
        return .create(try .init(metadata: metadata, document: document))
    }

    static func edit(_ draft: CoreRecordEditDraft, submission: CoreDocumentSubmission,
                     at now: Date, calendar: Calendar, protection: RecordProtection = .ordinary) throws -> LocalRecordMutation {
        guard protection == .ordinary else { throw RecordValidation.unsupportedProtection }
        let old = draft.baseline.metadata
        let metadata = RecordMetadata(reference: .init(object: old.reference.object, revision: .fresh()), title: draft.title,
            day: try CoreRecordDates.day(draft.dayText, defaultAt: nil, calendar: calendar), createdAt: old.createdAt,
            modifiedAt: try Instant(now), protection: protection)
        return .edit(.init(metadata: metadata, expectedRevision: old.reference.revision,
            documentContext: submission.context, documentEdits: submission.edits))
    }
}
