import Foundation

enum LegacyImageOutputSchema {
    static let version7 = LegacyCaptureSchema.version6.map { $0.replacingOccurrences(of: "format = 6", with: "format = 7") } + [
        """
        CREATE TABLE captured_imports (
            library TEXT NOT NULL, invocation TEXT NOT NULL, request TEXT NOT NULL, object TEXT NOT NULL,
            input BLOB NOT NULL, payload BLOB NOT NULL, PRIMARY KEY(library, invocation, request),
            FOREIGN KEY(library) REFERENCES store_scope(library))
        """
    ]
}
