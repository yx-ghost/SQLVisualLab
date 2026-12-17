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

        let cleanForAST = normalizeInExpressionsForAST(
            normalizeWithRecursiveForAST(scan.strippedSQL)
        ).trimmingCharacters(in: .whitespacesAndNewlines)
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
            let isRecursiveWith = hasLeadingWithRecursive(cleanForAST: scan.strippedSQL)
            let queryAST = buildQueryAST(
                from: statement,
                normalizedSQL: normalized,
                isRecursiveWith: isRecursiveWith
            )
            return SQLParseResult(
                status: .supported,
                dialect: dialect,
                statementKind: kind,
                normalizedSQL: normalized,
                astSummary: collector.build(),
                queryAST: queryAST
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

    private func hasLeadingWithRecursive(cleanForAST sql: String) -> Bool {
        let pattern = #"^\s*WITH\s+RECURSIVE\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(sql.startIndex..., in: sql)
        return regex.firstMatch(in: sql, options: [], range: range) != nil
    }

    /// Works around two `SwiftSqlParser` 1.1.0 parser quirks solely on the AST input copy:
    /// 1. `NOT IN (...)` has `NOT` consumed by an earlier `matchKeyword("NOT") && matchKeyword("LIKE")` check,
    ///    so rewrite `<lhs> NOT IN (...)` to `NOT (<lhs> IN (...))`.
    /// 2. `IN (SELECT ...)` requires double parens `IN ((SELECT ...))` for `parsePrimaryExpression()` to emit `SubqueryExpression`.
    private func normalizeInExpressionsForAST(_ sql: String) -> String {
        let step1 = rewriteNotInToNotPrefix(sql)
        return wrapInSubqueriesWithExtraParens(step1)
    }

    private func rewriteNotInToNotPrefix(_ sql: String) -> String {
        let chars = Array(sql)
        var result = ""
        var quote: Character?
        var i = 0

        func isIdentChar(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || c == "_" || c == "." || c == "`" || c == "\""
        }

        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                result.append(c)
                if c == q {
                    if i + 1 < chars.count, chars[i + 1] == q {
                        result.append(chars[i + 1])
                        i += 2
                        continue
                    }
                    quote = nil
                }
                i += 1
                continue
            }
            if c == "'" {
                quote = c
                result.append(c)
                i += 1
                continue
            }

            // Match `NOT` keyword at word boundary
            if (c == "N" || c == "n"),
               i + 3 <= chars.count,
               String(chars[i..<(i + 3)]).uppercased() == "NOT",
               (i == 0 || !isIdentChar(chars[i - 1])),
               (i + 3 == chars.count || !isIdentChar(chars[i + 3])) {
                var j = i + 3
                while j < chars.count && chars[j].isWhitespace { j += 1 }
                if j + 2 <= chars.count,
                   String(chars[j..<(j + 2)]).uppercased() == "IN",
                   (j + 2 == chars.count || !isIdentChar(chars[j + 2])) {
                    var k = j + 2
                    while k < chars.count && chars[k].isWhitespace { k += 1 }
                    if k < chars.count, chars[k] == "(" {
                        // Find matching ')' for the IN list
                        let scanner = TopLevelKeywordScanner(sql: sql)
                        if let closeParen = scanner.matchingParen(fromOpenIndex: k) {
                            // Extract the LHS identifier/token from the end of `result`
                            var rChars = Array(result)
                            while let last = rChars.last, last.isWhitespace { rChars.removeLast() }
                            var lhsEnd = rChars.count
                            while lhsEnd > 0 && isIdentChar(rChars[lhsEnd - 1]) {
                                lhsEnd -= 1
                            }
                            if lhsEnd < rChars.count {
                                let lhs = String(rChars[lhsEnd...])
                                let prefix = String(rChars[..<lhsEnd])
                                let inBody = String(chars[k...closeParen])
                                result = prefix + "NOT (" + lhs + " IN " + inBody + ")"
                                i = closeParen + 1
                                continue
                            }
                        }
                    }
                }
            }

            result.append(c)
            i += 1
        }
        return result
    }

    private func wrapInSubqueriesWithExtraParens(_ sql: String) -> String {
        let chars = Array(sql)
        var result = ""
        var quote: Character?
        var i = 0

        func isWordChar(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || c == "_"
        }

        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                result.append(c)
                if c == q {
                    if i + 1 < chars.count, chars[i + 1] == q {
                        result.append(chars[i + 1])
                        i += 2
                        continue
                    }
                    quote = nil
                }
                i += 1
                continue
            }
            if c == "'" || c == "\"" || c == "`" {
                quote = c
                result.append(c)
                i += 1
                continue
            }

            if (c == "I" || c == "i"),
               i + 2 <= chars.count,
               String(chars[i..<(i + 2)]).uppercased() == "IN",
               (i == 0 || !isWordChar(chars[i - 1])),
               (i + 2 == chars.count || !isWordChar(chars[i + 2])) {
                var j = i + 2
                while j < chars.count && chars[j].isWhitespace { j += 1 }
                if j < chars.count, chars[j] == "(" {
                    var k = j + 1
                    while k < chars.count && chars[k].isWhitespace { k += 1 }
                    let rest = String(chars[k...]).uppercased()
                    if rest.hasPrefix("SELECT ") || rest.hasPrefix("SELECT\n") || rest.hasPrefix("WITH ") || rest.hasPrefix("WITH\n") {
                        let scanner = TopLevelKeywordScanner(sql: sql)
                        if let closeParen = scanner.matchingParen(fromOpenIndex: j) {
                            let inner = String(chars[(j + 1)..<closeParen])
                            result.append("IN ((")
                            result.append(wrapInSubqueriesWithExtraParens(inner))
                            result.append("))")
                            i = closeParen + 1
                            continue
                        }
                    }
                }
            }

            result.append(c)
            i += 1
        }
        return result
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

// MARK: - Domain SQLQueryAST Mapping

private extension SwiftSQLParserService {
    struct TeachingMappingDegradation: Error {
        let status: TeachingAnalysisStatus
        let reason: String
    }

    func buildQueryAST(
        from statement: any Statement,
        normalizedSQL: String,
        isRecursiveWith: Bool
    ) -> SQLQueryAST {
        do {
            switch statement {
            case let plain as PlainSelect:
                let selectAST = try mapPlainSelect(plain, sql: normalizedSQL, baseOffset: 0)
                return .select(selectAST)

            case let withSelect as WithSelect:
                if isRecursiveWith {
                    return .unsupportedForTeaching(
                        status: .partial,
                        reason: "当前教学模拟器暂不支持递归 CTE（WITH RECURSIVE），仅执行真实查询。"
                    )
                }
                let cteRanges = locateCTERanges(in: normalizedSQL, count: withSelect.expressions.count)
                var ctes: [SQLCTEDefinitionAST] = []
                for (index, cte) in withSelect.expressions.enumerated() {
                    guard let ctePlain = cte.statement as? PlainSelect else {
                        return .unsupportedForTeaching(
                            status: .partial,
                            reason: "CTE \(cte.name) 包含当前教学模拟器暂不支持的查询结构。"
                        )
                    }
                    let fallbackRange = SQLSourceRange(start: 0, end: normalizedSQL.count)
                    let cteRange = index < cteRanges.count ? cteRanges[index] : fallbackRange
                    let cteSlice = slice(normalizedSQL, range: cteRange)
                    let cteSelect = try mapPlainSelect(ctePlain, sql: cteSlice, baseOffset: cteRange.start)
                    ctes.append(SQLCTEDefinitionAST(name: cte.name, query: cteSelect, range: cteRange))
                }
                guard let mainPlain = withSelect.body as? PlainSelect else {
                    return .unsupportedForTeaching(
                        status: .unsupported,
                        reason: "WITH 主查询包含当前教学模拟器暂不支持的语法结构（如集合运算）。"
                    )
                }
                let mainStart = cteRanges.last?.end ?? 0
                let mainRange = SQLSourceRange(start: mainStart, end: normalizedSQL.count)
                let mainSlice = slice(normalizedSQL, range: mainRange)
                let mainQuery = try mapPlainSelect(mainPlain, sql: mainSlice, baseOffset: mainStart)
                return .with(SQLWithQueryAST(isRecursive: false, ctes: ctes, mainQuery: mainQuery))

            case is SetOperationSelect:
                return .unsupportedForTeaching(
                    status: .partial,
                    reason: "当前教学模拟器暂不支持 UNION 等集合运算的动态步骤。"
                )

            default:
                return .unsupportedForTeaching(
                    status: .unsupported,
                    reason: "当前 SQL 结构暂不支持动态教学模拟。"
                )
            }
        } catch let error as TeachingMappingDegradation {
            return .unsupportedForTeaching(status: error.status, reason: error.reason)
        } catch {
            return .unsupportedForTeaching(
                status: .partial,
                reason: "当前 SQL 结构暂不支持动态教学模拟：\(error.localizedDescription)"
            )
        }
    }

    func mapPlainSelect(
        _ select: PlainSelect,
        sql: String,
        baseOffset: Int
    ) throws -> SQLSelectQueryAST {
        guard select.distinctOnExpressions.isEmpty else {
            throw TeachingMappingDegradation(status: .partial, reason: "当前教学模拟器暂不支持 DISTINCT ON。")
        }
        guard select.qualifyExpression == nil else {
            throw TeachingMappingDegradation(status: .partial, reason: "当前教学模拟器暂不支持 QUALIFY 子句。")
        }
        guard select.offset == nil && select.offsetExpression == nil else {
            throw TeachingMappingDegradation(status: .partial, reason: "当前教学模拟器暂不支持 OFFSET 分页偏移。")
        }

        let locator = SQLClauseLocator(sql: sql, baseOffset: baseOffset)

        let mappedSelectItems = try select.selectItems.map { try mapSelectItem($0) }
        guard let tableFrom = select.from as? TableFromItem else {
            throw TeachingMappingDegradation(
                status: .partial,
                reason: "当前教学模拟器暂不支持 FROM 子查询或派生表。"
            )
        }

        let fromRange = locator.fromRange()
        let fromTable = SQLTableRefAST(
            name: stripIdentifierQuotes(tableFrom.name),
            alias: tableFrom.alias.map(stripIdentifierQuotes),
            range: fromRange
        )

        var mappedJoins: [SQLJoinClauseAST] = []
        let joinRanges = locator.joinRanges(count: select.joins.count)
        for (index, join) in select.joins.enumerated() {
            let joinType: SQLJoinTypeAST
            switch join.type {
            case .inner:
                joinType = .inner
            case .left:
                joinType = .left
            default:
                throw TeachingMappingDegradation(
                    status: .partial,
                    reason: "当前教学模拟器仅支持 INNER JOIN 与 LEFT JOIN。"
                )
            }
            guard !join.isNatural, join.usingColumns.isEmpty else {
                throw TeachingMappingDegradation(
                    status: .partial,
                    reason: "当前教学模拟器暂不支持 NATURAL JOIN 或 USING 子句。"
                )
            }
            guard let joinTableItem = join.fromItem as? TableFromItem else {
                throw TeachingMappingDegradation(
                    status: .partial,
                    reason: "当前教学模拟器暂不支持 JOIN 子查询。"
                )
            }
            guard let onExpr = join.onExpression else {
                throw TeachingMappingDegradation(
                    status: .partial,
                    reason: "JOIN 缺少 ON 条件。"
                )
            }
            let mappedCond = try mapExpression(onExpr)
            let range = index < joinRanges.count ? joinRanges[index] : fromRange
            let condText = locator.conditionText(inJoinRange: range) ?? formatExpr(mappedCond)
            let joinTable = SQLTableRefAST(
                name: stripIdentifierQuotes(joinTableItem.name),
                alias: joinTableItem.alias.map(stripIdentifierQuotes),
                range: range
            )
            mappedJoins.append(
                SQLJoinClauseAST(
                    type: joinType,
                    table: joinTable,
                    condition: mappedCond,
                    conditionText: condText,
                    range: range
                )
            )
        }

        var whereClause: SQLWhereClauseAST?
        if let whereExpr = select.whereExpression {
            let mapped = try mapExpression(whereExpr)
            let range = locator.clauseRange(keyword: "WHERE")
            let text = locator.clauseBodyText(keyword: "WHERE") ?? formatExpr(mapped)
            whereClause = SQLWhereClauseAST(expr: mapped, text: text, range: range)
        }

        var groupByClause: SQLGroupByClauseAST?
        if !select.groupByExpressions.isEmpty {
            let keys = try select.groupByExpressions.map { expr -> SQLGroupKeyAST in
                guard let idExpr = expr as? IdentifierExpression else {
                    throw TeachingMappingDegradation(
                        status: .partial,
                        reason: "当前教学模拟器仅支持按字段名进行 GROUP BY。"
                    )
                }
                let (q, col) = splitQualifiedIdentifier(idExpr.name)
                return SQLGroupKeyAST(qualifier: q, name: col)
            }
            let range = locator.clauseRange(keyword: "GROUP")
            let text = locator.clauseBodyText(keyword: "GROUP") ?? keys.map { key in
                key.qualifier.map { "\($0).\(key.name)" } ?? key.name
            }.joined(separator: ", ")
            groupByClause = SQLGroupByClauseAST(keys: keys, text: text, range: range)
        }

        var havingClause: SQLHavingClauseAST?
        if let havingExpr = select.havingExpression {
            let mapped = try mapExpression(havingExpr)
            let range = locator.clauseRange(keyword: "HAVING")
            let text = locator.clauseBodyText(keyword: "HAVING") ?? formatExpr(mapped)
            havingClause = SQLHavingClauseAST(expr: mapped, text: text, range: range)
        }

        var orderByClause: SQLOrderByClauseAST?
        if !select.orderBy.isEmpty {
            let items = try select.orderBy.map { elem -> SQLOrderItemAST in
                guard let idExpr = elem.expression as? IdentifierExpression else {
                    throw TeachingMappingDegradation(
                        status: .partial,
                        reason: "当前教学模拟器仅支持按字段名或别名进行 ORDER BY。"
                    )
                }
                let (q, col) = splitQualifiedIdentifier(idExpr.name)
                return SQLOrderItemAST(
                    qualifier: q,
                    name: col,
                    ascending: elem.direction != .descending
                )
            }
            let range = locator.clauseRange(keyword: "ORDER")
            let text = locator.clauseBodyText(keyword: "ORDER") ?? items.map { item in
                let name = item.qualifier.map { "\($0).\(item.name)" } ?? item.name
                return item.ascending ? name : "\(name) DESC"
            }.joined(separator: ", ")
            orderByClause = SQLOrderByClauseAST(items: items, text: text, range: range)
        }

        var limitClause: SQLLimitClauseAST?
        if let limitValue = select.limit {
            limitClause = SQLLimitClauseAST(
                count: limitValue,
                range: locator.clauseRange(keyword: "LIMIT")
            )
        } else if let topValue = select.top {
            limitClause = SQLLimitClauseAST(
                count: topValue,
                range: locator.selectRange()
            )
        } else if select.limitExpression != nil {
            throw TeachingMappingDegradation(
                status: .partial,
                reason: "当前教学模拟器仅支持整数常量 LIMIT。"
            )
        }

        return SQLSelectQueryAST(
            isDistinct: select.isDistinct,
            selectItems: mappedSelectItems,
            selectRange: locator.selectRange(),
            fromTable: fromTable,
            fromRange: fromRange,
            joins: mappedJoins,
            whereClause: whereClause,
            groupBy: groupByClause,
            havingClause: havingClause,
            orderBy: orderByClause,
            limit: limitClause
        )
    }

    func mapSelectItem(_ item: any SelectItem) throws -> SQLSelectItemAST {
        if let all = item as? AllColumnsSelectItem {
            guard all.exceptColumns.isEmpty, all.replacements.isEmpty else {
                throw TeachingMappingDegradation(
                    status: .partial,
                    reason: "当前教学模拟器暂不支持 SELECT * EXCEPT / REPLACE。"
                )
            }
            return SQLSelectItemAST(kind: .star(tableQualifier: nil), alias: nil)
        }

        guard let exprItem = item as? ExpressionSelectItem else {
            throw TeachingMappingDegradation(
                status: .partial,
                reason: "当前教学模拟器暂不支持该 SELECT 投影项。"
            )
        }

        let alias = exprItem.alias.map(stripIdentifierQuotes)
        if let idExpr = exprItem.expression as? IdentifierExpression {
            let upper = stripIdentifierQuotes(idExpr.name).uppercased()
            if upper == "TRUE" {
                return SQLSelectItemAST(kind: .constant(.bool(true)), alias: alias)
            }
            if upper == "FALSE" {
                return SQLSelectItemAST(kind: .constant(.bool(false)), alias: alias)
            }
            let (q, col) = splitQualifiedIdentifier(idExpr.name)
            if col == "*" {
                return SQLSelectItemAST(kind: .star(tableQualifier: q), alias: alias)
            }
            return SQLSelectItemAST(kind: .column(qualifier: q, name: col), alias: alias)
        }

        if exprItem.expression is NumberLiteralExpression
            || exprItem.expression is StringLiteralExpression
            || exprItem.expression is NullLiteralExpression
        {
            let literal = try mapExpression(exprItem.expression)
            return SQLSelectItemAST(kind: .constant(literal), alias: alias)
        }

        if let fnExpr = exprItem.expression as? FunctionExpression {
            let agg = try mapAggregateFunction(fnExpr)
            if case let .aggregate(fnName, isStar, qualifier, colName) = agg {
                return SQLSelectItemAST(
                    kind: .aggregate(funcName: fnName, isStar: isStar, qualifier: qualifier, columnName: colName),
                    alias: alias
                )
            }
        }

        throw TeachingMappingDegradation(
            status: .partial,
            reason: "当前教学模拟器暂不支持 SELECT 中的复杂表达式投影。"
        )
    }

    func mapExpression(_ expr: any SwiftSqlParser.Expression) throws -> SQLExprAST {
        switch expr {
        case let idExpr as IdentifierExpression:
            let raw = stripIdentifierQuotes(idExpr.name)
            let upper = raw.uppercased()
            if upper == "TRUE" { return .bool(true) }
            if upper == "FALSE" { return .bool(false) }
            let (q, col) = splitQualifiedIdentifier(idExpr.name)
            return .column(qualifier: q, name: col)

        case let strExpr as StringLiteralExpression:
            return .string(strExpr.value)

        case let numExpr as NumberLiteralExpression:
            let raw: String
            if numExpr.value.rounded() == numExpr.value,
               abs(numExpr.value) < Double(Int64.max) {
                raw = String(Int64(numExpr.value))
            } else {
                raw = String(numExpr.value)
            }
            return .number(numExpr.value, raw: raw)

        case is NullLiteralExpression:
            return .null

        case let isNull as IsNullExpression:
            return .isNull(try mapExpression(isNull.expression), negated: isNull.isNegated)

        case let unary as UnaryExpression:
            switch unary.operator {
            case .not:
                return .not(try mapExpression(unary.expression))
            case .minus:
                if let num = unary.expression as? NumberLiteralExpression {
                    let negated = -num.value
                    let raw = negated.rounded() == negated && abs(negated) < Double(Int64.max)
                        ? String(Int64(negated))
                        : String(negated)
                    return .number(negated, raw: raw)
                }
                throw TeachingMappingDegradation(status: .partial, reason: "当前教学模拟器暂不支持复杂一元负号表达式。")
            case .plus:
                if let num = unary.expression as? NumberLiteralExpression {
                    let raw = num.value.rounded() == num.value && abs(num.value) < Double(Int64.max)
                        ? String(Int64(num.value))
                        : String(num.value)
                    return .number(num.value, raw: raw)
                }
                throw TeachingMappingDegradation(status: .partial, reason: "当前教学模拟器暂不支持复杂一元正号表达式。")
            }

        case let binary as BinaryExpression:
            let lhs = try mapExpression(binary.left)
            let rhs = try mapExpression(binary.right)
            switch binary.operator {
            case .and:
                return .and(lhs, rhs)
            case .or:
                return .or(lhs, rhs)
            case .equals:
                return .comparison(lhs: lhs, op: "=", rhs: rhs)
            case .notEquals:
                return .comparison(lhs: lhs, op: "!=", rhs: rhs)
            case .lessThan:
                return .comparison(lhs: lhs, op: "<", rhs: rhs)
            case .lessThanOrEquals:
                return .comparison(lhs: lhs, op: "<=", rhs: rhs)
            case .greaterThan:
                return .comparison(lhs: lhs, op: ">", rhs: rhs)
            case .greaterThanOrEquals:
                return .comparison(lhs: lhs, op: ">=", rhs: rhs)
            default:
                throw TeachingMappingDegradation(
                    status: .partial,
                    reason: "当前教学模拟器暂不支持运算符 \(binary.operator.rawValue)。"
                )
            }

        case let fnExpr as FunctionExpression:
            return try mapAggregateFunction(fnExpr)

        case let inList as InListExpression:
            let lhs = try mapExpression(inList.expression)
            if inList.values.count == 1, let sub = inList.values[0] as? SubqueryExpression {
                guard let plainSub = sub.statement as? PlainSelect else {
                    throw TeachingMappingDegradation(
                        status: .partial,
                        reason: "当前教学模拟器仅支持单条 SELECT 作为 IN 子查询。"
                    )
                }
                let mappedSub = try mapPlainSelect(plainSub, sql: formatPlainSelectFallback(plainSub), baseOffset: 0)
                return .inSubquery(expr: lhs, subquery: mappedSub, negated: inList.isNegated)
            }
            let mappedValues = try inList.values.map { try mapExpression($0) }
            return .inList(expr: lhs, values: mappedValues, negated: inList.isNegated)

        case let exists as ExistsExpression:
            guard let plainSub = exists.statement as? PlainSelect else {
                throw TeachingMappingDegradation(
                    status: .partial,
                    reason: "当前教学模拟器仅支持单条 SELECT 作为 EXISTS 子查询。"
                )
            }
            let mappedSub = try mapPlainSelect(plainSub, sql: formatPlainSelectFallback(plainSub), baseOffset: 0)
            return .exists(subquery: mappedSub)

        case is SubqueryExpression:
            throw TeachingMappingDegradation(
                status: .partial,
                reason: "当前教学模拟器暂不支持标量子查询动态模拟。"
            )

        default:
            throw TeachingMappingDegradation(
                status: .partial,
                reason: "当前教学模拟器暂不支持该复杂表达式。"
            )
        }
    }

    func mapAggregateFunction(_ fnExpr: FunctionExpression) throws -> SQLExprAST {
        if fnExpr.overClause != nil {
            throw TeachingMappingDegradation(
                status: .partial,
                reason: "当前教学模拟器暂不支持窗口函数（OVER）。"
            )
        }
        guard let aggFunc = SQLAggregateFuncAST(rawValue: fnExpr.name.uppercased()) else {
            throw TeachingMappingDegradation(
                status: .partial,
                reason: "当前教学模拟器暂不支持函数 \(fnExpr.name)。"
            )
        }
        if fnExpr.arguments.isEmpty {
            guard aggFunc == .count else {
                throw TeachingMappingDegradation(status: .partial, reason: "\(aggFunc.rawValue) 缺少参数。")
            }
            return .aggregate(funcName: .count, isStar: true, qualifier: nil, columnName: nil)
        }
        guard fnExpr.arguments.count == 1 else {
            throw TeachingMappingDegradation(status: .partial, reason: "聚合函数 \(aggFunc.rawValue) 仅支持单参数。")
        }
        let arg = fnExpr.arguments[0]
        if let idArg = arg as? IdentifierExpression {
            if idArg.name == "*" {
                guard aggFunc == .count else {
                    throw TeachingMappingDegradation(status: .partial, reason: "\(aggFunc.rawValue) 不支持 * 参数。")
                }
                return .aggregate(funcName: .count, isStar: true, qualifier: nil, columnName: nil)
            }
            let (q, col) = splitQualifiedIdentifier(idArg.name)
            return .aggregate(funcName: aggFunc, isStar: false, qualifier: q, columnName: col)
        }
        if let rawArg = arg as? RawExpression, rawArg.sql.trimmingCharacters(in: .whitespacesAndNewlines) == "*" {
            guard aggFunc == .count else {
                throw TeachingMappingDegradation(status: .partial, reason: "\(aggFunc.rawValue) 不支持 * 参数。")
            }
            return .aggregate(funcName: .count, isStar: true, qualifier: nil, columnName: nil)
        }
        throw TeachingMappingDegradation(status: .partial, reason: "聚合函数 \(aggFunc.rawValue) 仅支持字段参数。")
    }

    func splitQualifiedIdentifier(_ raw: String) -> (String?, String) {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false).map {
            stripIdentifierQuotes(String($0))
        }
        if parts.count >= 2 {
            return (parts[parts.count - 2], parts[parts.count - 1])
        }
        return (nil, stripIdentifierQuotes(raw))
    }

    func stripIdentifierQuotes(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2 {
            if (trimmed.hasPrefix("`") && trimmed.hasSuffix("`")) ||
               (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) {
                return String(trimmed.dropFirst().dropLast())
            }
        }
        return trimmed
    }

    func formatExpr(_ expr: SQLExprAST) -> String {
        switch expr {
        case let .column(q, name):
            return q.map { "\($0).\(name)" } ?? name
        case let .aggregate(fn, isStar, q, col):
            if isStar { return "\(fn.rawValue)(*)" }
            let target = q.map { "\($0).\(col ?? "")" } ?? (col ?? "")
            return "\(fn.rawValue)(\(target))"
        case let .number(_, raw):
            return raw
        case let .string(value):
            return "'\(value)'"
        case let .bool(value):
            return value ? "TRUE" : "FALSE"
        case .null:
            return "NULL"
        case let .isNull(inner, negated):
            return "\(formatExpr(inner)) IS \(negated ? "NOT NULL" : "NULL")"
        case let .comparison(lhs, op, rhs):
            return "\(formatExpr(lhs)) \(op) \(formatExpr(rhs))"
        case let .and(lhs, rhs):
            return "\(formatExpr(lhs)) AND \(formatExpr(rhs))"
        case let .or(lhs, rhs):
            return "\(formatExpr(lhs)) OR \(formatExpr(rhs))"
        case let .not(inner):
            return "NOT \(formatExpr(inner))"
        case let .inList(lhs, values, negated):
            let list = values.map { formatExpr($0) }.joined(separator: ", ")
            return "\(formatExpr(lhs)) \(negated ? "NOT IN" : "IN") (\(list))"
        case let .inSubquery(lhs, _, negated):
            return "\(formatExpr(lhs)) \(negated ? "NOT IN" : "IN") (SELECT ...)"
        case .exists:
            return "EXISTS (SELECT ...)"
        }
    }

    func formatPlainSelectFallback(_ select: PlainSelect) -> String {
        "SELECT * FROM \((select.from as? TableFromItem)?.name ?? "")"
    }

    func slice(_ sql: String, range: SQLSourceRange) -> String {
        let safeStart = max(0, min(range.start, sql.count))
        let safeEnd = max(safeStart, min(range.end, sql.count))
        let startIndex = sql.index(sql.startIndex, offsetBy: safeStart)
        let endIndex = sql.index(sql.startIndex, offsetBy: safeEnd)
        return String(sql[startIndex..<endIndex])
    }

    func locateCTERanges(in sql: String, count: Int) -> [SQLSourceRange] {
        guard count > 0 else { return [] }
        let scanner = TopLevelKeywordScanner(sql: sql)
        var ranges: [SQLSourceRange] = []
        var searchFrom = 0
        if let withPos = scanner.firstTopLevelKeyword("WITH", from: 0) {
            searchFrom = withPos.end
        }
        for _ in 0..<count {
            guard let asPos = scanner.firstTopLevelKeyword("AS", from: searchFrom),
                  let openParen = scanner.firstTopLevelChar("(", from: asPos.end),
                  let closeParen = scanner.matchingParen(fromOpenIndex: openParen)
            else {
                break
            }
            let nameStart = scanner.firstNonWhitespaceOffset(from: searchFrom) ?? searchFrom
            ranges.append(SQLSourceRange(start: nameStart, end: closeParen + 1))
            searchFrom = closeParen + 1
            if let comma = scanner.firstTopLevelChar(",", from: searchFrom) {
                searchFrom = comma + 1
            }
        }
        return ranges
    }
}

private struct SQLClauseLocator {
    let sql: String
    let baseOffset: Int
    private let scanner: TopLevelKeywordScanner
    private let clauseOrder: [(keyword: String, range: SQLSourceRange)]

    init(sql: String, baseOffset: Int) {
        self.sql = sql
        self.baseOffset = baseOffset
        self.scanner = TopLevelKeywordScanner(sql: sql)

        let keywords = ["SELECT", "FROM", "WHERE", "GROUP", "HAVING", "ORDER", "LIMIT"]
        var found: [(String, Int, Int)] = []
        for kw in keywords {
            if let match = scanner.firstTopLevelKeyword(kw, from: 0) {
                found.append((kw, match.start, match.end))
            }
        }
        found.sort { $0.1 < $1.1 }

        var computed: [(String, SQLSourceRange)] = []
        for idx in found.indices {
            let start = found[idx].1
            let end = idx + 1 < found.count ? found[idx + 1].1 : sql.count
            let trimmedEnd = scanner.trimmedEndOffset(from: start, to: end)
            computed.append((found[idx].0, SQLSourceRange(start: baseOffset + start, end: baseOffset + trimmedEnd)))
        }
        self.clauseOrder = computed
    }

    func selectRange() -> SQLSourceRange {
        clauseRange(keyword: "SELECT")
    }

    func fromRange() -> SQLSourceRange {
        let full = clauseRange(keyword: "FROM")
        let joinPositions = scanner.topLevelJoinStarts()
        let localFromStart = full.start - baseOffset
        if let firstJoin = joinPositions.first(where: { $0 > localFromStart && ($0 + baseOffset) < full.end }) {
            let trimmedEnd = scanner.trimmedEndOffset(from: localFromStart, to: firstJoin)
            return SQLSourceRange(start: full.start, end: baseOffset + trimmedEnd)
        }
        return full
    }

    func joinRanges(count: Int) -> [SQLSourceRange] {
        guard count > 0 else { return [] }
        let joinStarts = scanner.topLevelJoinStarts()
        let fromEnd = clauseRange(keyword: "FROM").end - baseOffset
        var result: [SQLSourceRange] = []
        for idx in 0..<min(count, joinStarts.count) {
            let start = joinStarts[idx]
            let nextStart = idx + 1 < joinStarts.count ? joinStarts[idx + 1] : fromEnd
            let trimmedEnd = scanner.trimmedEndOffset(from: start, to: nextStart)
            result.append(SQLSourceRange(start: baseOffset + start, end: baseOffset + trimmedEnd))
        }
        return result
    }

    func conditionText(inJoinRange range: SQLSourceRange) -> String? {
        let localStart = max(0, range.start - baseOffset)
        let localEnd = max(localStart, min(sql.count, range.end - baseOffset))
        let startIdx = sql.index(sql.startIndex, offsetBy: localStart)
        let endIdx = sql.index(sql.startIndex, offsetBy: localEnd)
        let slice = String(sql[startIdx..<endIdx])
        let localScanner = TopLevelKeywordScanner(sql: slice)
        guard let onMatch = localScanner.firstTopLevelKeyword("ON", from: 0) else { return nil }
        let bodyStart = slice.index(slice.startIndex, offsetBy: onMatch.end)
        return String(slice[bodyStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func clauseRange(keyword: String) -> SQLSourceRange {
        clauseOrder.first(where: { $0.keyword == keyword })?.range
            ?? SQLSourceRange(start: baseOffset, end: baseOffset + sql.count)
    }

    func clauseBodyText(keyword: String) -> String? {
        guard let range = clauseOrder.first(where: { $0.keyword == keyword })?.range else { return nil }
        let localStart = max(0, range.start - baseOffset)
        let localEnd = max(localStart, min(sql.count, range.end - baseOffset))
        guard let kwMatch = scanner.firstTopLevelKeyword(keyword, from: localStart) else { return nil }
        var bodyStart = kwMatch.end
        if keyword == "GROUP" || keyword == "ORDER",
           let byMatch = scanner.firstTopLevelKeyword("BY", from: bodyStart),
           byMatch.start < localEnd {
            bodyStart = byMatch.end
        }
        let sIdx = sql.index(sql.startIndex, offsetBy: min(bodyStart, localEnd))
        let eIdx = sql.index(sql.startIndex, offsetBy: localEnd)
        let text = String(sql[sIdx..<eIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

private struct TopLevelKeywordScanner {
    private let chars: [Character]

    init(sql: String) {
        self.chars = Array(sql)
    }

    func firstTopLevelKeyword(_ target: String, from startOffset: Int) -> (start: Int, end: Int)? {
        let upperTarget = target.uppercased()
        var quote: Character?
        var inLineComment = false
        var inBlockComment = false
        var depth = 0
        var i = max(0, startOffset)

        while i < chars.count {
            let c = chars[i]
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            if inLineComment {
                if c == "\n" || c == "\r" { inLineComment = false }
                i += 1; continue
            }
            if inBlockComment {
                if c == "*", next == "/" { inBlockComment = false; i += 2; continue }
                i += 1; continue
            }
            if let q = quote {
                if c == q {
                    if next == q { i += 2; continue }
                    quote = nil
                }
                i += 1; continue
            }
            if c == "-", next == "-" { inLineComment = true; i += 2; continue }
            if c == "/", next == "*" { inBlockComment = true; i += 2; continue }
            if c == "'" || c == "\"" || c == "`" { quote = c; i += 1; continue }
            if c == "(" { depth += 1; i += 1; continue }
            if c == ")" { depth = max(0, depth - 1); i += 1; continue }

            if depth == 0 && (c.isLetter || c == "_") {
                let start = i
                var word = ""
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    word.append(chars[i])
                    i += 1
                }
                if word.uppercased() == upperTarget {
                    return (start, i)
                }
                continue
            }
            i += 1
        }
        return nil
    }

    func topLevelJoinStarts() -> [Int] {
        var starts: [Int] = []
        var offset = 0
        while let joinMatch = firstTopLevelKeyword("JOIN", from: offset) {
            var start = joinMatch.start
            let prefixKeywords = ["INNER", "LEFT", "RIGHT", "FULL", "CROSS"]
            let before = String(chars[offset..<joinMatch.start])
            for kw in prefixKeywords {
                if let prev = TopLevelKeywordScanner(sql: before).firstTopLevelKeyword(kw, from: 0) {
                    let afterPrev = String(before[before.index(before.startIndex, offsetBy: prev.end)...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if afterPrev.isEmpty {
                        start = offset + prev.start
                        break
                    }
                }
            }
            starts.append(start)
            offset = joinMatch.end
        }
        return starts
    }

    func firstTopLevelChar(_ target: Character, from startOffset: Int) -> Int? {
        var quote: Character?
        var depth = 0
        var i = max(0, startOffset)
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                if c == q { quote = nil }
                i += 1; continue
            }
            if c == "'" || c == "\"" || c == "`" { quote = c; i += 1; continue }
            if depth == 0 && c == target { return i }
            if c == "(" { depth += 1 }
            else if c == ")" { depth = max(0, depth - 1) }
            i += 1
        }
        return nil
    }

    func matchingParen(fromOpenIndex openIndex: Int) -> Int? {
        var quote: Character?
        var depth = 0
        var i = openIndex
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                if c == q { quote = nil }
                i += 1; continue
            }
            if c == "'" || c == "\"" || c == "`" { quote = c; i += 1; continue }
            if c == "(" { depth += 1 }
            else if c == ")" {
                depth -= 1
                if depth == 0 { return i }
            }
            i += 1
        }
        return nil
    }

    func firstNonWhitespaceOffset(from startOffset: Int) -> Int? {
        var i = max(0, startOffset)
        while i < chars.count {
            if !chars[i].isWhitespace { return i }
            i += 1
        }
        return nil
    }

    func trimmedEndOffset(from start: Int, to end: Int) -> Int {
        var i = min(end, chars.count)
        while i > start && chars[i - 1].isWhitespace {
            i -= 1
        }
        return i
    }
}
