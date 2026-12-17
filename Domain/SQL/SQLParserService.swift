import Foundation

enum SQLDialect: String, CaseIterable, Codable, Sendable {
    case auto
    case mysql
    case postgresql
}

enum SQLStatementKind: String, Sendable {
    case select
    case with
    case unsupported
}

struct SQLASTSummary: Equatable, Sendable {
    let cteNames: [String]
    let referencedTables: [String]
    let hasSetOperation: Bool
    let hasSubquery: Bool
    let hasWindowFunction: Bool
    let hasDistinct: Bool
    let hasGroupBy: Bool
    let hasHaving: Bool
    let hasOrderBy: Bool
    let hasLimit: Bool
}

enum SQLParseStatus: Equatable, Sendable {
    case supported
    case unsupported(reason: String)
}

struct SQLParseResult: Equatable, Sendable {
    let status: SQLParseStatus
    let dialect: SQLDialect
    let statementKind: SQLStatementKind
    let normalizedSQL: String?
    let astSummary: SQLASTSummary?
    let queryAST: SQLQueryAST?

    init(
        status: SQLParseStatus,
        dialect: SQLDialect,
        statementKind: SQLStatementKind,
        normalizedSQL: String?,
        astSummary: SQLASTSummary? = nil,
        queryAST: SQLQueryAST? = nil
    ) {
        self.status = status
        self.dialect = dialect
        self.statementKind = statementKind
        self.normalizedSQL = normalizedSQL
        self.astSummary = astSummary
        self.queryAST = queryAST
    }
}

protocol SQLParserService: Sendable {
    func parse(_ sql: String, dialect: SQLDialect) -> SQLParseResult
}

struct ConservativeSQLParserService: SQLParserService {
    func parse(_ sql: String, dialect: SQLDialect = .auto) -> SQLParseResult {
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return unsupported("SQL 为空。", dialect: dialect)
        }

        var quote: Character?
        var inLineComment = false
        var inBlockComment = false
        var semicolonCount = 0
        var contentAfterSemicolon = false
        var tokens: [String] = []
        var token = ""

        func flushToken() {
            guard !token.isEmpty else { return }
            tokens.append(token.uppercased())
            token = ""
        }

        let characters = Array(trimmed)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            let nextCharacter: Character? = index + 1 < characters.count ? characters[index + 1] : nil

            if inLineComment {
                if character == "\n" || character == "\r" {
                    inLineComment = false
                }
                index += 1
                continue
            }

            if inBlockComment {
                if character == "*", nextCharacter == "/" {
                    inBlockComment = false
                    index += 2
                    continue
                }
                index += 1
                continue
            }

            if let activeQuote = quote {
                if character == activeQuote {
                    if nextCharacter == activeQuote {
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
                index += 2
                continue
            }

            if character == "/", nextCharacter == "*" {
                flushToken()
                inBlockComment = true
                index += 2
                continue
            }

            if character == "'" || character == "\"" || character == "`" {
                flushToken()
                quote = character
            } else if character == ";" {
                flushToken()
                semicolonCount += 1
            } else if character.isLetter || character == "_" {
                if semicolonCount > 0 { contentAfterSemicolon = true }
                token.append(character)
            } else {
                if semicolonCount > 0 && !character.isWhitespace { contentAfterSemicolon = true }
                flushToken()
            }
            index += 1
        }
        flushToken()

        guard !inBlockComment else { return unsupported("块注释未闭合。", dialect: dialect) }
        guard quote == nil else { return unsupported("引号未闭合。", dialect: dialect) }
        guard semicolonCount <= 1, !contentAfterSemicolon else {
            return unsupported("不允许执行多条 SQL 语句。", dialect: dialect)
        }
        guard let first = tokens.first else { return unsupported("无法识别 SQL 类型。", dialect: dialect) }
        guard first == "SELECT" || first == "WITH" else {
            return unsupported("当前只支持 SELECT 或 WITH 查询。", dialect: dialect, kind: .unsupported)
        }

        let dangerous = Set(["INSERT", "UPDATE", "DELETE", "DROP", "ALTER", "CREATE", "COPY", "ATTACH", "INSTALL", "LOAD"])
        if let keyword = tokens.dropFirst().first(where: { dangerous.contains($0) }) {
            return unsupported("查询包含不支持的语句：\(keyword)。", dialect: dialect,
                               kind: first == "WITH" ? .with : .select)
        }
        guard first != "WITH" || tokens.contains("SELECT") else {
            return unsupported("WITH 查询必须最终产生 SELECT 结果。", dialect: dialect, kind: .with)
        }

        let normalized = trimmed.hasSuffix(";")
            ? String(trimmed.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed
        return SQLParseResult(status: .supported,
                              dialect: dialect,
                              statementKind: first == "WITH" ? .with : .select,
                              normalizedSQL: normalized)
    }

    private func unsupported(_ reason: String, dialect: SQLDialect,
                             kind: SQLStatementKind = .unsupported) -> SQLParseResult {
        SQLParseResult(status: .unsupported(reason: reason), dialect: dialect,
                       statementKind: kind, normalizedSQL: nil)
    }

}
