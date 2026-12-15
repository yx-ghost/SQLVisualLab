import DuckDB
import Foundation

final class DuckDBEngine: DatabaseEngine {
    private let database: Database
    private let connection: Connection
    private let maxResultRows = 10_000
    private let parser: SQLParserService = ConservativeSQLParserService()

    init() throws {
        database = try Database(store: .inMemory)
        connection = try database.connect()
    }

    func load(table: ImportedTable) throws {
        let tableIdentifier = quoteIdentifier(table.name)
        let columnDefinitions = table.columns.map { column in
            "\(quoteIdentifier(column.name)) \(duckDBType(for: column.inferredType))"
        }.joined(separator: ", ")
        try connection.execute("CREATE OR REPLACE TABLE \(tableIdentifier) (\(columnDefinitions))")

        let placeholders = Array(repeating: "?", count: table.columns.count).joined(separator: ", ")
        let statement = try PreparedStatement(
            connection: connection,
            query: "INSERT INTO \(tableIdentifier) VALUES (\(placeholders))"
        )

        for row in table.rows {
            guard row.count == table.columns.count else { continue }
            for (index, value) in row.enumerated() {
                try bind(value: value, type: table.columns[index].inferredType, at: index + 1,
                         statement: statement)
            }
            _ = try statement.execute()
        }
    }

    func query(_ sql: String, dialect: SQLDialect = .auto) throws -> QueryResult {
        let parsed = parser.parse(sql, dialect: dialect)
        guard case .supported = parsed.status, let normalized = parsed.normalizedSQL else {
            if case let .unsupported(reason) = parsed.status {
                if reason.contains("多条 SQL") { throw QueryExecutionError.multipleStatements }
                if reason == "SQL 为空。" { throw QueryExecutionError.emptySQL }
                throw QueryExecutionError.unsupportedSQLMessage(reason)
            }
            throw QueryExecutionError.unsupportedSQL
        }
        let boundedQuery = "SELECT * FROM (\(normalized)) AS __sqlvl_result LIMIT \(maxResultRows + 1)"
        let result = try connection.query(boundedQuery)
        let rowCount = Int(result.rowCount)
        guard rowCount <= maxResultRows else {
            throw QueryExecutionError.tooManyRows(limit: maxResultRows)
        }

        let columns = (0..<result.columnCount).map { result.columnName(at: $0) }
        var rows: [[String?]] = []
        rows.reserveCapacity(rowCount)
        for rowIndex in 0..<result.rowCount {
            rows.append((0..<result.columnCount).map { columnIndex in
                valueAsString(result.column(at: columnIndex), row: rowIndex)
            })
        }
        return QueryResult(columns: columns, rows: rows)
    }

    private func valueAsString(_ column: Column<Void>, row: DBInt) -> String? {
        switch column.underlyingDatabaseType {
        case .boolean:
            return column.cast(to: Bool.self)[row].map { $0 ? "true" : "false" }
        case .tinyint:
            return column.cast(to: Int8.self)[row].map { String($0) }
        case .smallint:
            return column.cast(to: Int16.self)[row].map { String($0) }
        case .integer:
            return column.cast(to: Int32.self)[row].map { String($0) }
        case .bigint:
            return column.cast(to: Int64.self)[row].map { String($0) }
        case .utinyint:
            return column.cast(to: UInt8.self)[row].map { String($0) }
        case .usmallint:
            return column.cast(to: UInt16.self)[row].map { String($0) }
        case .uinteger:
            return column.cast(to: UInt32.self)[row].map { String($0) }
        case .ubigint:
            return column.cast(to: UInt64.self)[row].map { String($0) }
        case .hugeint:
            return column.cast(to: IntHuge.self)[row].map { String(describing: $0) }
        case .uhugeint:
            return column.cast(to: UIntHuge.self)[row].map { String(describing: $0) }
        case .float:
            return column.cast(to: Float.self)[row].map { String($0) }
        case .double:
            return column.cast(to: Double.self)[row].map { String($0) }
        case .decimal:
            return column.cast(to: Decimal.self)[row].map { String(describing: $0) }
        case .varchar, .uuid, .enum:
            return column.cast(to: String.self)[row]
        default:
            return nil
        }
    }

    private func bind(value: String, type: CSVColumnType, at index: Int,
                      statement: PreparedStatement) throws {
        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try statement.bind(nil as String?, at: index)
            return
        }
        switch type {
        case .integer:
            guard let number = Int64(value.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw QueryExecutionError.queryFailed("整数列包含非法值。")
            }
            try statement.bind(number, at: index)
        case .decimal:
            guard let number = Double(value.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw QueryExecutionError.queryFailed("小数列包含非法值。")
            }
            try statement.bind(number, at: index)
        case .boolean:
            try statement.bind(value.lowercased() == "true", at: index)
        case .text:
            try statement.bind(value, at: index)
        }
    }

    private func duckDBType(for type: CSVColumnType) -> String {
        switch type {
        case .text: return "VARCHAR"
        case .integer: return "BIGINT"
        case .decimal: return "DOUBLE"
        case .boolean: return "BOOLEAN"
        }
    }

    private func quoteIdentifier(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }
}
