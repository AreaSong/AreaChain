import CoreContracts

public enum DomainValidation: Error, Equatable, Sendable {
    case blankTitle
    case invalidDate
    case invalidInstant
    case invalidTimeZone
    case invalidInterval
    case inactiveDefinition
    case staleRevision
    case unchangedRevision
    case invalidTransition(from: OccurrenceState, command: OccurrenceCommand)
    case skippingNotAllowed
}
