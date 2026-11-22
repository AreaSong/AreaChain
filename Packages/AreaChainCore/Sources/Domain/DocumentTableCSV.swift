import Foundation

public enum DocumentTableCSVError: Error, Equatable, Sendable {
    case empty, malformed, nonRectangular, byteLimit, shapeLimit
}

/// 文字 CSV 的处理预算独立于资料库中既有表格及资源的容量。
public enum DocumentTableCSV {
    public static let maximumBytes = 1_048_576
    public static let maximumRows = 1_000
    public static let maximumColumns = 128
    public static let maximumCells = 32_768

    public static func decode(_ data: Data) throws -> [[String]] {
        guard data.count <= maximumBytes else { throw DocumentTableCSVError.byteLimit }
        var parser = Parser(data)
        return try parser.read()
    }

    public static func encode(_ table: DocumentTable) throws -> Data {
        guard table.rows.count <= maximumRows, table.columns.count <= maximumColumns,
              table.rows.count * table.columns.count <= maximumCells else { throw DocumentTableCSVError.shapeLimit }
        var output = Data()
        func append(_ byte: UInt8) throws {
            guard output.count < maximumBytes else { throw DocumentTableCSVError.byteLimit }
            output.append(byte)
        }
        for row in table.rows {
            for (index, cell) in row.cells.enumerated() {
                if index > 0 { try append(44) }
                // 全部格加引号，首格的字面 BOM 及空格也能无损往返。
                try append(34)
                for byte in cell.text.utf8 {
                    if byte == 34 { try append(34) }
                    try append(byte)
                }
                try append(34)
            }
            try append(13); try append(10)
        }
        return output
    }

    private enum Field { case start, bare, quoted, afterQuote }

    private struct Parser {
        let source: [UInt8]
        var rows: [[String]] = []
        var row: [String] = []
        var field: [UInt8] = []
        var cellCount = 0
        private var state = Field.start

        init(_ data: Data) {
            source = Array(data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data)
        }

        mutating func read() throws -> [[String]] {
            var index = 0
            while index < source.count {
                let byte = source[index]
                index += 1
                if state == .quoted {
                    if byte == 34 { state = .afterQuote } else { field.append(byte) }
                    continue
                }
                switch byte {
                case 34:
                    if state == .afterQuote { field.append(byte) }
                    else if state != .start { throw DocumentTableCSVError.malformed }
                    state = .quoted
                case 44: try finishField()
                case 10: try finishRow()
                case 13:
                    guard index < source.count, source[index] == 10 else { throw DocumentTableCSVError.malformed }
                    index += 1
                    try finishRow()
                default:
                    guard state != .afterQuote else { throw DocumentTableCSVError.malformed }
                    state = .bare; field.append(byte)
                }
            }
            guard state != .quoted else { throw DocumentTableCSVError.malformed }
            // 末尾的记录分隔符不产生额外行，逗号后的空末格仍属于当前行。
            if state != .start || !row.isEmpty { try finishRow() }
            guard !rows.isEmpty else { throw DocumentTableCSVError.empty }
            return rows
        }

        private mutating func finishField() throws {
            guard row.count < DocumentTableCSV.maximumColumns, cellCount < DocumentTableCSV.maximumCells else {
                throw DocumentTableCSVError.shapeLimit
            }
            guard let text = String(validating: field, as: UTF8.self) else { throw DocumentTableCSVError.malformed }
            row.append(text); cellCount += 1
            field.removeAll(keepingCapacity: true); state = .start
        }

        private mutating func finishRow() throws {
            guard rows.count < DocumentTableCSV.maximumRows else { throw DocumentTableCSVError.shapeLimit }
            try finishField()
            if let first = rows.first, first.count != row.count { throw DocumentTableCSVError.nonRectangular }
            rows.append(row); row = []
        }
    }
}
