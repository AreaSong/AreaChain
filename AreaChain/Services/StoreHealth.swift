import Foundation
import Observation

@Observable
final class StoreHealth {
    static let shared = StoreHealth()

    var isUsingMemoryFallback = false
    var openError: String?
    private(set) var diagnosticStorage: ProjectSupport.DiagnosticStorage = .unknown

    func apply(_ session: PersistenceSession) {
        isUsingMemoryFallback = session.isFallback
        openError = session.openError
        diagnosticStorage = session.isFallback ? .fallback : .opened
    }
}
