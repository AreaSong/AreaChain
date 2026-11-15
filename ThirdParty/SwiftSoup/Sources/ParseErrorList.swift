//
//  ParseErrorList.swift
//  SwiftSoup
//
//  Created by Nabil Chatbi on 19/10/16.
//

import Foundation

public class ParseErrorList {
    private static let INITIAL_CAPACITY: Int = 16
    private let maxSize: Int
    private let initialCapacity: Int
    private var array: Array<ParseError?> = Array<ParseError>()
    private var discardedDiagnostics = false
    public var diagnostics: [ParseError] { array.compactMap { $0 } }
    public var diagnosticCount: Int { array.count }
    public var diagnosticLimitReached: Bool { maxSize > 0 && array.count >= maxSize }
    public var diagnosticsWereTruncated: Bool { discardedDiagnostics }


    init(_ initialCapacity: Int, _ maxSize: Int) {
        self.maxSize = maxSize
        self.initialCapacity = initialCapacity
        // Reserving storage must not count as already-recorded errors.
        array.reserveCapacity(max(0, min(initialCapacity, maxSize)))
    }

    func canAddError() -> Bool {
        let available = array.count < maxSize
        if !available && maxSize > 0 { discardedDiagnostics = true }
        return available
    }

    func getMaxSize() -> Int {
        return maxSize
    }

    static func noTracking() -> ParseErrorList {
        return ParseErrorList(0, 0)
    }

    static func tracking(_ maxSize: Int) -> ParseErrorList {
        return ParseErrorList(INITIAL_CAPACITY, maxSize)
    }

    //    // you need to provide the Equatable functionality
    //    static func ==(leftFoo: Foo, rightFoo: Foo) -> Bool {
    //        return ObjectIdentifier(leftFoo) == ObjectIdentifier(rightFoo)
    //    }

    open func add(_ e: ParseError) {
        array.append(e)
    }

    open func add(_ index: Int, _ element: ParseError) {
        array.insert(element, at: index)
    }

}
