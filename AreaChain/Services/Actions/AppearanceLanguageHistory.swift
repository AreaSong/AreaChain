import Foundation

/// 已确认写入的逐字段历史。撤销修改物理修订，但回到原操作的逻辑位置。
@MainActor final class AppearanceLanguageHistory {
    @MainActor
    enum Baseline {
        case defaults(LocalPreferenceSnapshot)
        case file(LocalPreferenceRecord)

        func stamp(_ field: LocalPreferenceField) -> Stamp {
            switch self {
            case .defaults(let snapshot): .defaults(snapshot.source, snapshot.historyRevision, snapshot.raw)
            case .file(let record): .file(record.identity, record.fieldRevisions[field], record.values.value(for: field))
            }
        }

        func value(_ field: LocalPreferenceField) -> LocalPreferenceValue? {
            switch self {
            case .defaults(let snapshot): snapshot.storedValue
            case .file(let record): record.values.value(for: field)
            }
        }

        func write(_ value: LocalPreferenceValue, prefs: AppPreferences, validate: (() throws -> Void)?) -> AppPreferences.LocalWrite {
            switch self {
            case .defaults(let snapshot): prefs.setLocalPreference(value, expecting: snapshot, validateBeforeWrite: validate)
            case .file(let record): .file(prefs.applyLocalPreferences(basedOn: record, changes: [value], validateBeforeCommit: validate))
            }
        }

        /// 这里只取写入时冻结的读回或文件回执，避免事件回调造成的后来变化进入本次历史。
        init?(confirmed outcome: AppPreferences.LocalWrite) {
            switch outcome {
            case .legacy(let result):
                guard result.readback == .matches, let after = result.after else { return nil }
                self = .defaults(after)
            case .file(.committed(let record)), .file(.committedCleanupPending(let record)), .file(.noChange(let record)):
                self = .file(record)
            default: return nil
            }
        }

        init(field: LocalPreferenceField, prefs: AppPreferences) throws {
            if prefs.usesLegacyLocalPreferences { self = .defaults(prefs.readLocalSetting(field)) }
            else {
                guard let published = prefs.committedLocalPreferenceRecord, case .record(let record) = prefs.readLocalPreferenceRecord(),
                      record.identity == published.identity, record.migrationID == published.migrationID,
                      record.recordRevision >= published.recordRevision else {
                    throw AppearanceLanguageHistory.failure("pref.feedback.readUnavailable", prefs: prefs)
                }
                self = .file(record)
            }
        }
    }

    enum Stamp: Equatable {
        case defaults(LocalPreferenceSource, UInt64, LocalPreferenceRawValue)
        case file(LocalPreferenceStoreIdentity, UInt64, LocalPreferenceValue)
    }

    struct Transition {
        let beforeValue: LocalPreferenceValue
        let afterValue: LocalPreferenceValue
        let beforeID: UUID
        let afterID: UUID
    }

    struct Head {
        let stamp: Stamp
        let id: UUID
    }

    private var heads: [LocalPreferenceField: Head] = [:]
    private var replayValidation: (() throws -> Void)?

    func invalidate(_ field: LocalPreferenceField) { heads.removeValue(forKey: field) }

    func confirm(before: Baseline, after: Baseline, from oldValue: LocalPreferenceValue,
                 to newValue: LocalPreferenceValue) -> Transition? {
        let field = newValue.field
        let oldStamp = before.stamp(field), current = heads[field]
        let beforeID = current.flatMap { $0.stamp == oldStamp ? $0.id : nil } ?? UUID()
        let afterID = oldValue == newValue ? beforeID : UUID()
        heads[field] = .init(stamp: after.stamp(field), id: afterID)
        guard oldValue != newValue else { return nil }
        return .init(beforeValue: oldValue, afterValue: newValue, beforeID: beforeID, afterID: afterID)
    }

    func validatingReplay<Value>(_ validate: @escaping () throws -> Void, perform: () throws -> Value) rethrows -> Value {
        let previous = replayValidation
        replayValidation = validate
        defer { replayValidation = previous }
        return try perform()
    }

    func validateReplayContext() throws { try replayValidation?() }

    func replay(_ transition: Transition, undo: Bool, prefs: AppPreferences) throws -> String? {
        let origin = undo ? transition.afterValue : transition.beforeValue
        let target = undo ? transition.beforeValue : transition.afterValue
        let originID = undo ? transition.afterID : transition.beforeID
        let field = origin.field
        let baseline = try Baseline(field: field, prefs: prefs)
        guard let stored = baseline.value(field) else { throw Self.failure("pref.feedback.readUnavailable", prefs: prefs) }
        guard let head = heads[field], head.id == originID, head.stamp == baseline.stamp(field), stored == origin else {
            throw Self.failure("pref.feedback.historyChanged", prefs: prefs)
        }
        let outcome = baseline.write(target, prefs: prefs, validate: replayValidation)
        let feedback = try AppearanceLanguageFeedback.confirm(outcome, requested: target, prefs: prefs)
        guard let after = Baseline(confirmed: outcome) else { throw Self.failure("pref.feedback.readUnavailable", prefs: prefs) }
        heads[field] = .init(stamp: after.stamp(field), id: undo ? transition.beforeID : transition.afterID)
        return feedback.warning
    }

    static func failure(_ key: String.LocalizationValue, prefs: AppPreferences) -> ActionExecutionError {
        .executionFailed(L10n.string(key, locale: prefs.resolvedLocale))
    }
}
