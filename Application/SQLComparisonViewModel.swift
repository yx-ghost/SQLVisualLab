import Combine
import Foundation

struct SQLComparisonPreset: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let description: String
    let leftSQL: String
    let rightSQL: String
}

@MainActor
final class SQLComparisonViewModel: ObservableObject {
    @Published var leftSQL: String
    @Published var rightSQL: String
    @Published var dialect: SQLDialect = .auto
    @Published private(set) var report: SQLComparisonReport?
    @Published private(set) var isRunning: Bool = false

    private let teachingEngine: SQLTeachingEngineProtocol
    private let parser: SQLParserService

    static let builtInPresets: [SQLComparisonPreset] = [
        SQLComparisonPreset(
            id: "inner_vs_left",
            title: "INNER JOIN vs LEFT JOIN",
            description: "对比内连接与左外连接：未匹配行是否被保留并扩展为 NULL。",
            leftSQL: """
            SELECT d.name AS dept_name, e.name AS emp_name
            FROM employees e
            INNER JOIN departments d ON e.dept_id = d.id
            ORDER BY e.id;
            """,
            rightSQL: """
            SELECT d.name AS dept_name, e.name AS emp_name
            FROM employees e
            LEFT JOIN departments d ON e.dept_id = d.id
            ORDER BY e.id;
            """
        ),
        SQLComparisonPreset(
            id: "where_vs_having",
            title: "WHERE vs HAVING",
            description: "对比分组前过滤（WHERE）与分组后聚合过滤（HAVING）的差异。",
            leftSQL: """
            SELECT dept_id, COUNT(*) AS emp_count
            FROM employees
            WHERE salary >= 10000
            GROUP BY dept_id
            ORDER BY dept_id;
            """,
            rightSQL: """
            SELECT dept_id, COUNT(*) AS emp_count
            FROM employees
            GROUP BY dept_id
            HAVING COUNT(*) >= 2
            ORDER BY dept_id;
            """
        )
    ]

    init(
        leftSQL: String = SQLComparisonViewModel.builtInPresets[0].leftSQL,
        rightSQL: String = SQLComparisonViewModel.builtInPresets[0].rightSQL,
        teachingEngine: SQLTeachingEngineProtocol = SQLTeachingEngine(),
        parser: SQLParserService = SwiftSQLParserService()
    ) {
        self.leftSQL = leftSQL
        self.rightSQL = rightSQL
        self.teachingEngine = teachingEngine
        self.parser = parser
    }

    func applyPreset(_ preset: SQLComparisonPreset) {
        leftSQL = preset.leftSQL
        rightSQL = preset.rightSQL
        report = nil
    }

    func runComparison(tables: [ImportedTable]) {
        guard !tables.isEmpty else {
            let emptyErr = SQLComparisonSideResult(
                label: "SQL A",
                sql: leftSQL,
                queryResult: nil,
                teachingAnalysis: nil,
                errorMessage: "请先导入至少一张数据表或加载内置示例数据。"
            )
            let emptyRight = SQLComparisonSideResult(
                label: "SQL B",
                sql: rightSQL,
                queryResult: nil,
                teachingAnalysis: nil,
                errorMessage: "请先导入至少一张数据表或加载内置示例数据。"
            )
            report = SQLComparisonDiffEngine.buildReport(left: emptyErr, right: emptyRight)
            return
        }

        isRunning = true
        defer { isRunning = false }

        let leftSide = executeSide(label: "SQL A", sql: leftSQL, tables: tables)
        let rightSide = executeSide(label: "SQL B", sql: rightSQL, tables: tables)
        report = SQLComparisonDiffEngine.buildReport(left: leftSide, right: rightSide)
    }

    private func executeSide(
        label: String,
        sql: String,
        tables: [ImportedTable]
    ) -> SQLComparisonSideResult {
        let parseResult = parser.parse(sql, dialect: dialect)
        guard case .supported = parseResult.status, let normalized = parseResult.normalizedSQL else {
            let reason: String
            if case let .unsupported(msg) = parseResult.status {
                reason = msg
            } else {
                reason = "当前只支持只读 SELECT 或 WITH 查询。"
            }
            return SQLComparisonSideResult(
                label: label,
                sql: sql,
                queryResult: nil,
                teachingAnalysis: nil,
                errorMessage: reason
            )
        }

        do {
            let engine = try DuckDBEngine()
            for table in tables {
                try engine.load(table: table)
            }
            let result = try engine.query(normalized)
            let teaching = teachingEngine.analyze(
                sql: normalized,
                dialect: dialect,
                tables: tables,
                actualResult: result
            )
            return SQLComparisonSideResult(
                label: label,
                sql: normalized,
                queryResult: result,
                teachingAnalysis: teaching,
                errorMessage: nil
            )
        } catch {
            return SQLComparisonSideResult(
                label: label,
                sql: sql,
                queryResult: nil,
                teachingAnalysis: nil,
                errorMessage: error.localizedDescription
            )
        }
    }
}
