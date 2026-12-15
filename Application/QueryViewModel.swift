import Combine
import Foundation

@MainActor
final class QueryViewModel: ObservableObject {
    @Published var sqlText = ""
    @Published var selectedDialect: SQLDialect = .auto
    @Published private(set) var result: QueryResult?
    @Published private(set) var teachingAnalysis: TeachingAnalysisResult?
    @Published private(set) var history: [SQLHistoryEntry] = []
    @Published private(set) var errorMessage: String?

    private var engine: DatabaseEngine?
    private var loadedTables: [ImportedTable] = []
    private let sqlFileImporter = SQLFileImporter()
    private let teachingEngine: SQLTeachingEngineProtocol

    init(teachingEngine: SQLTeachingEngineProtocol = SQLTeachingEngine()) {
        self.teachingEngine = teachingEngine
        engine = try? DuckDBEngine()
    }

    func load(table: ImportedTable) {
        guard let engine else {
            errorMessage = QueryExecutionError.databaseUnavailable.errorDescription
            return
        }
        do {
            try engine.load(table: table)
            if let existingIndex = loadedTables.firstIndex(where: { $0.name == table.name }) {
                loadedTables[existingIndex] = table
            } else {
                loadedTables.append(table)
            }
            sqlText = "SELECT * FROM \(quoteIdentifier(table.name)) LIMIT 100"
            result = nil
            teachingAnalysis = nil
            errorMessage = nil
        } catch let error as LocalizedError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = "数据表创建失败。"
        }
    }

    @discardableResult
    func restore(tables: [ImportedTable], selectedTableName: String?) -> Bool {
        guard let newEngine = try? DuckDBEngine() else {
            engine = nil
            errorMessage = QueryExecutionError.databaseUnavailable.errorDescription
            return false
        }

        do {
            for table in tables {
                try newEngine.load(table: table)
            }
            engine = newEngine
            loadedTables = tables
            result = nil
            teachingAnalysis = nil
            errorMessage = nil
            if let selectedTableName,
               let selectedTable = tables.first(where: { $0.name == selectedTableName }) {
                sqlText = "SELECT * FROM \(quoteIdentifier(selectedTable.name)) LIMIT 100"
            } else {
                sqlText = ""
            }
            return true
        } catch let error as LocalizedError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = "项目查询上下文恢复失败。"
        }
        return false
    }

    func execute() {
        guard let engine else {
            errorMessage = QueryExecutionError.databaseUnavailable.errorDescription
            return
        }
        do {
            let queryResult = try engine.query(sqlText, dialect: selectedDialect)
            result = queryResult
            teachingAnalysis = teachingEngine.analyze(
                sql: sqlText,
                dialect: selectedDialect,
                tables: loadedTables,
                actualResult: queryResult
            )
            errorMessage = nil
            recordHistory(sql: sqlText, dialect: selectedDialect, rowCount: queryResult.rows.count, succeeded: true, errorMessage: nil)
        } catch let error as LocalizedError {
            result = nil
            teachingAnalysis = nil
            errorMessage = error.errorDescription
            recordHistory(sql: sqlText, dialect: selectedDialect, rowCount: nil, succeeded: false, errorMessage: error.errorDescription)
        } catch {
            result = nil
            teachingAnalysis = nil
            errorMessage = "查询失败。"
            recordHistory(sql: sqlText, dialect: selectedDialect, rowCount: nil, succeeded: false, errorMessage: "查询失败。")
        }
    }

    func applyHistoryEntry(_ entry: SQLHistoryEntry) {
        sqlText = entry.sql
        selectedDialect = entry.dialect
        result = nil
        teachingAnalysis = nil
        errorMessage = nil
    }

    func clearHistory() {
        history.removeAll()
    }

    private func recordHistory(
        sql: String,
        dialect: SQLDialect,
        rowCount: Int?,
        succeeded: Bool,
        errorMessage: String?
    ) {
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let entry = SQLHistoryEntry(
            sql: trimmed,
            dialect: dialect,
            rowCount: rowCount,
            succeeded: succeeded,
            errorMessage: errorMessage
        )
        history.insert(entry, at: 0)
        if history.count > 50 {
            history = Array(history.prefix(50))
        }
    }

    func importSQL(from url: URL) {
        do {
            sqlText = try sqlFileImporter.readSQL(from: url)
            result = nil
            teachingAnalysis = nil
            errorMessage = nil
        } catch let error as LocalizedError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = "SQL 文件读取失败。"
        }
    }

    private func quoteIdentifier(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }
}
