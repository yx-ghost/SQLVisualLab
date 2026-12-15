import Foundation

struct QueryResult: Equatable, Sendable {
    let columns: [String]
    let rows: [[String?]]
}

struct SQLHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let sql: String
    let dialect: SQLDialect
    let executedAt: Date
    let rowCount: Int?
    let succeeded: Bool
    let errorMessage: String?

    init(
        id: UUID = UUID(),
        sql: String,
        dialect: SQLDialect,
        executedAt: Date = Date(),
        rowCount: Int?,
        succeeded: Bool,
        errorMessage: String?
    ) {
        self.id = id
        self.sql = sql
        self.dialect = dialect
        self.executedAt = executedAt
        self.rowCount = rowCount
        self.succeeded = succeeded
        self.errorMessage = errorMessage
    }
}

protocol DatabaseEngine {
    func load(table: ImportedTable) throws
    func query(_ sql: String, dialect: SQLDialect) throws -> QueryResult
}

extension DatabaseEngine {
    func query(_ sql: String) throws -> QueryResult {
        try query(sql, dialect: .auto)
    }
}

enum QueryExecutionError: LocalizedError, Equatable {
    case databaseUnavailable
    case unsupportedSQL
    case unsupportedSQLMessage(String)
    case emptySQL
    case multipleStatements
    case queryFailed(String)
    case tooManyRows(limit: Int)

    var errorDescription: String? {
        switch self {
        case .databaseUnavailable:
            return "本地 DuckDB 不可用。"
        case .unsupportedSQL:
            return "当前只支持单条 SELECT 或 WITH 查询。"
        case let .unsupportedSQLMessage(message):
            return message
        case .emptySQL:
            return "请输入 SQL 查询。"
        case .multipleStatements:
            return "不允许执行多条 SQL 语句。"
        case let .queryFailed(message):
            return "查询执行失败：\(message)"
        case let .tooManyRows(limit):
            return "查询结果超过限制（最多 \(limit) 行）。请增加 WHERE 或 LIMIT。"
        }
    }
}
