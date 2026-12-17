import Foundation
import SwiftSqlParser

/// Adapter isolating `SwiftSqlParser` behind the domain `SQLParserService` protocol.
struct SwiftSQLParserService: SQLParserService {
    func parse(_ sql: String, dialect: SQLDialect = .auto) -> SQLParseResult {
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return unsupported("SQL 为空。", dialect: dialect)
        }

        let scan: LexicalScanResult
        do {
            scan = try scanAndStripComments(trimmed)
        } catch let error as LexicalScanError {
            return unsupported(error.message, dialect: dialect)
        } catch {
            return unsupported("SQL 词法解析失败。", dialect: dialect)
        }

        guard let firstToken = scan.tokens.first else {
            return unsupported("无法识别 SQL 类型。", dialect: dialect)
        }

        let dangerousKeywords: Set<String> = [
            "INSERT", "UPDATE", "DELETE", "DROP", "ALTER", "CREATE",
            "TRUNCATE", "MERGE", "REPLACE", "COPY", "ATTACH", "INSTALL", "LOAD"
        ]
        if dangerousKeywords.contains(firstToken) {
            return unsupported("当前只支持只读 SELECT 或 WITH 查询，不支持 \(firstToken) 语句。", dialect: dialect)
        }
        if let dangerous = scan.tokens.dropFirst().first(where: { dangerousKeywords.contains($0) }) {
            let kind: SQLStatementKind = firstToken == "WITH" ? .with : (firstToken == "SELECT" ? .select : .unsupported)
            return unsupported("查询包含不支持的语句：\(dangerous)。", dialect: dialect, kind: kind)
        }

        let cleanForAST = normalizeWithRecursiveForAST(scan.strippedSQL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanForAST.isEmpty else {
            return unsupported("无法识别 SQL 类型。", dialect: dialect)
        }

        let options = makeParserOptions(for: dialect)
        let statement: any Statement
        do {
            statement = try SqlParser().parseStatement(cleanForAST, options: options)
        } catch let error as SqlParseError {
            return unsupported(mapParseError(error), dialect: dialect)
        } catch {
            return unsupported("SQL 语法解析失败。", dialect: dialect)
        }

        var collector = ASTSummaryCollector()
        do {
            let kind = try validateAndCollect(statement: statement, collector: &collector)
            let normalized = normalizedSQL(from: trimmed)
            return SQLParseResult(
                status: .supported,
                dialect: dialect,
                statementKind: kind,
                normalizedSQL: normalized,
                astSummary: collector.build()
            )
        } catch let error as ASTValidationError {
            return unsupported(error.message, dialect: dialect, kind: error.kind)
        } catch {
            return unsupported("当前只支持只读 SELECT 或 WITH 查询。", dialect: dialect)
        }
    }

    private func makeParserOptions(for dialect: SQLDialect) -> ParserOptions {
        switch dialect {
        case .mysql:
            return ParserOptions(dialectFeatures: [.mysql])
        case .postgresql:
            return ParserOptions(dialectFeatures: [.postgres])
        case .auto:
            return ParserOptions(dialectFeatures: [.mysql, .postgres])
        }
    }

    private func normalizedSQL(from trimmed: String) -> String {
        guard trimmed.hasSuffix(";") else { return trimmed }
        return String(trimmed.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `SwiftSqlParser` 1.1.0's `parseWithSelect()` does not consume the `RECURSIVE` keyword after `WITH`.
    /// Strip a leading `WITH RECURSIVE` to `WITH` solely for AST parsing while preserving `normalizedSQL` intact.
    private func normalizeWithRecursiveForAST(_ sql: String) -> String {
        let pattern = #"^\s*WITH\s+RECURSIVE\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return sql
        }
        let range = NSRange(sql.startIndex..., in: sql)
        return regex.stringByReplacingMatches(in: sql, options: [], range: range, withTemplate: "WITH")
    }

    private func mapParseError(_ error: SqlParseError) -> String {
        switch error {
        case .emptyInput:
            return "SQL 为空。"
        case .emptyStatement:
            return "SQL 语句为空。"
        case .unsupportedSyntax(let diagnostic):
            if diagnostic.message.isEmpty {
                return "SQL 包含不支持的语法。"
            }
            return "SQL 语法错误或暂不支持：\(diagnostic.message)"
        }
    }

    private func unsupported(
        _ reason: String,
        dialect: SQLDialect,
        kind: SQLStatementKind = .unsupported
    ) -> SQLParseResult {
        SQLParseResult(
            status: .unsupported(reason: reason),
            dialect: dialect,
            statementKind: kind,
            normalizedSQL: nil,
            astSummary: nil
        )
    }
}

// MARK: - Lexical Pre-Validation

private extension SwiftSQLParserService {
    struct LexicalScanResult {
        let strippedSQL: String
        let tokens: [String]
    }

    struct LexicalScanError: Error {
        let message: String
    }

    func scanAndStripComments(_ input: String) throws -> LexicalScanResult {
        var quote: Character?
        var inLineComment = false
        var inBlockComment = false
        var semicolonCount = 0
        var contentAfterSemicolon = false
        var tokens: [String] = []
        var token = ""
        var stripped = ""
        stripped.reserveCapacity(input.count)

        func flushToken() {
            guard !token.isEmpty else { return }
            tokens.append(token.uppercased())
            token = ""
        }

        let characters = Array(input)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            let nextCharacter: Character? = index + 1 < characters.count ? characters[index + 1] : nil

            if inLineComment {
                if character == "\n" || character == "\r" {
                    inLineComment = false
                    stripped.append(character)
                } else {
                    stripped.append(" ")
                }
                index += 1
                continue
            }

            if inBlockComment {
                if character == "*", nextCharacter == "/" {
                    inBlockComment = false
                    stripped.append("  ")
                    index += 2
                    continue
                }
                stripped.append(character == "\n" ? "\n" : " ")
                index += 1
                continue
            }

            if let activeQuote = quote {
                stripped.append(character)
                if character == activeQuote {
                    if nextCharacter == activeQuote {
                        stripped.append(nextCharacter!)
                        index += 2
                        continue
                    }
                    quote = nil
                }
                index += 1
                continue
            }

            if character == "-", nextCharacter == "-" {
                flushToken()
                inLineComment = true
                stripped.append("  ")
                index += 2
                continue
            }

            if character == "/", nextCharacter == "*" {
                flushToken()
                inBlockComment = true
                stripped.append("  ")
                index += 2
                continue
            }

            if character == "'" || character == "\"" || character == "`" {
                flushToken()
                if semicolonCount > 0 { contentAfterSemicolon = true }
                quote = character
                stripped.append(character)
            } else if character == ";" {
                flushToken()
                semicolonCount += 1
                // Strip trailing semicolon before AST parsing; multi-statement check rejects > 1.
                stripped.append(" ")
            } else if character.isLetter || character == "_" {
                if semicolonCount > 0 { contentAfterSemicolon = true }
                token.append(character)
                stripped.append(character)
            } else {
                if semicolonCount > 0 && !character.isWhitespace {
                    contentAfterSemicolon = true
                }
                flushToken()
                stripped.append(character)
            }
            index += 1
        }
        flushToken()

        guard !inBlockComment else {
            throw LexicalScanError(message: "块注释未闭合。")
        }
        guard quote == nil else {
            throw LexicalScanError(message: "引号未闭合。")
        }
        guard semicolonCount <= 1, !contentAfterSemicolon else {
            throw LexicalScanError(message: "不允许执行多条 SQL 语句。")
        }

        return LexicalScanResult(strippedSQL: stripped, tokens: tokens)
    }
}

// MARK: - AST Whitelist Validation & Summary Extraction

private extension SwiftSQLParserService {
    struct ASTValidationError: Error {
        let message: String
        let kind: SQLStatementKind
    }

    struct ASTSummaryCollector {
        var cteNames: [String] = []
        var referencedTables: [String] = []
        var seenTables: Set<String> = []
        var hasSetOperation = false
        var hasSubquery = false
        var hasWindowFunction = false
        var hasDistinct = false
        var hasGroupBy = false
        var hasHaving = false
        var hasOrderBy = false
        var hasLimit = false

        mutating func addTable(_ name: String) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seenTables.contains(trimmed) else { return }
            seenTables.insert(trimmed)
            referencedTables.append(trimmed)
        }

        func build() -> SQLASTSummary {
            SQLASTSummary(
                cteNames: cteNames,
                referencedTables: referencedTables,
                hasSetOperation: hasSetOperation,
                hasSubquery: hasSubquery,
                hasWindowFunction: hasWindowFunction,
                hasDistinct: hasDistinct,
                hasGroupBy: hasGroupBy,
                hasHaving: hasHaving,
                hasOrderBy: hasOrderBy,
                hasLimit: hasLimit
            )
        }
    }

    func validateAndCollect(
        statement: any Statement,
        collector: inout ASTSummaryCollector
    ) throws -> SQLStatementKind {
        switch statement {
        case let plain as PlainSelect:
            try collectPlainSelect(plain, collector: &collector)
            return .select

        case let withSelect as WithSelect:
            for cte in withSelect.expressions {
                collector.cteNames.append(cte.name)
                _ = try validateAndCollect(statement: cte.statement, collector: &collector)
            }
            _ = try validateAndCollect(statement: withSelect.body, collector: &collector)
            return .with

        case let setOp as SetOperationSelect:
            collector.hasSetOperation = true
            if !setOp.orderBy.isEmpty { collector.hasOrderBy = true }
            if setOp.limit != nil || setOp.limitExpression != nil { collector.hasLimit = true }
            _ = try validateAndCollect(statement: setOp.left, collector: &collector)
            _ = try validateAndCollect(statement: setOp.right, collector: &collector)
            return .select

        case is InsertStatement, is UpdateStatement, is DeleteStatement, is MergeStatement, is ReplaceStatement:
            throw ASTValidationError(message: "当前只支持只读 SELECT 或 WITH 查询，不允许执行写入操作。", kind: .unsupported)

        case is CreateTableStatement, is CreateIndexStatement, is CreateViewStatement, is CreatePolicyStatement,
             is AlterTableStatement, is DropTableStatement, is TruncateTableStatement:
            throw ASTValidationError(message: "当前只支持只读 SELECT 或 WITH 查询，不允许执行 DDL 语句。", kind: .unsupported)

        case let unsupported as UnsupportedStatement:
            let detail = unsupported.diagnostic.message
            throw ASTValidationError(
                message: detail.isEmpty ? "SQL 包含不支持的语法。" : "SQL 语法暂不支持：\(detail)",
                kind: .unsupported
            )

        case is RawStatement:
            throw ASTValidationError(message: "当前只支持 SELECT 或 WITH 查询。", kind: .unsupported)

        default:
            throw ASTValidationError(message: "当前只支持 SELECT 或 WITH 查询。", kind: .unsupported)
        }
    }

    func collectPlainSelect(_ select: PlainSelect, collector: inout ASTSummaryCollector) throws {
        if select.isDistinct || !select.distinctOnExpressions.isEmpty {
            collector.hasDistinct = true
        }
        if !select.groupByExpressions.isEmpty {
            collector.hasGroupBy = true
        }
        if select.havingExpression != nil {
            collector.hasHaving = true
        }
        if !select.orderBy.isEmpty {
            collector.hasOrderBy = true
        }
        if select.limit != nil || select.limitExpression != nil || select.top != nil {
            collector.hasLimit = true
        }

        try collectFromItem(select.from, collector: &collector)
        for join in select.joins {
            try collectFromItem(join.fromItem, collector: &collector)
            if let onExpr = join.onExpression {
                try collectExpression(onExpr, collector: &collector)
            }
        }

        for item in select.selectItems {
            if let exprItem = item as? ExpressionSelectItem {
                try collectExpression(exprItem.expression, collector: &collector)
            } else if let allItem = item as? AllColumnsSelectItem {
                for replacement in allItem.replacements {
                    try collectExpression(replacement.expression, collector: &collector)
                }
            }
        }

        if let whereExpr = select.whereExpression {
            try collectExpression(whereExpr, collector: &collector)
        }
        for expr in select.groupByExpressions {
            try collectExpression(expr, collector: &collector)
        }
        if let havingExpr = select.havingExpression {
            try collectExpression(havingExpr, collector: &collector)
        }
        for orderElem in select.orderBy {
            try collectExpression(orderElem.expression, collector: &collector)
        }
    }

    func collectFromItem(_ item: any FromItem, collector: inout ASTSummaryCollector) throws {
        switch item {
        case let table as TableFromItem:
            collector.addTable(table.name)
        case let subquery as SubqueryFromItem:
            collector.hasSubquery = true
            _ = try validateAndCollect(statement: subquery.statement, collector: &collector)
        case let sample as TableSampleFromItem:
            try collectFromItem(sample.source, collector: &collector)
        default:
            break
        }
    }

    func collectExpression(_ expression: any SwiftSqlParser.Expression, collector: inout ASTSummaryCollector) throws {
        switch expression {
        case let subquery as SubqueryExpression:
            collector.hasSubquery = true
            _ = try validateAndCollect(statement: subquery.statement, collector: &collector)
        case let exists as ExistsExpression:
            collector.hasSubquery = true
            _ = try validateAndCollect(statement: exists.statement, collector: &collector)
        case let fn as FunctionExpression:
            if fn.overClause != nil {
                collector.hasWindowFunction = true
            }
            for arg in fn.arguments {
                try collectExpression(arg, collector: &collector)
            }
        case let binary as BinaryExpression:
            try collectExpression(binary.left, collector: &collector)
            try collectExpression(binary.right, collector: &collector)
        case let unary as UnaryExpression:
            try collectExpression(unary.expression, collector: &collector)
        case let isNull as IsNullExpression:
            try collectExpression(isNull.expression, collector: &collector)
        case let inList as InListExpression:
            try collectExpression(inList.expression, collector: &collector)
            for value in inList.values {
                try collectExpression(value, collector: &collector)
            }
        case let between as BetweenExpression:
            try collectExpression(between.expression, collector: &collector)
            try collectExpression(between.lowerBound, collector: &collector)
            try collectExpression(between.upperBound, collector: &collector)
        case let caseExpr as CaseExpression:
            if let base = caseExpr.baseExpression {
                try collectExpression(base, collector: &collector)
            }
            for clause in caseExpr.whenClauses {
                try collectExpression(clause.condition, collector: &collector)
                try collectExpression(clause.result, collector: &collector)
            }
            if let elseExpr = caseExpr.elseExpression {
                try collectExpression(elseExpr, collector: &collector)
            }
        case let cast as CastExpression:
            try collectExpression(cast.expression, collector: &collector)
        default:
            break
        }
    }
}
