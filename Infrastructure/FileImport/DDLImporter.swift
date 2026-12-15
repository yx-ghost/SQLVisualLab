import Foundation

struct DDLImportResult: Equatable, Sendable {
    let tables: [ImportedTable]
    let suggestedRelationships: [TableRelationship]
}

enum DDLImportError: LocalizedError, Equatable {
    case emptyInput
    case noCreateTableFound
    case invalidSyntax(String)

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "请输入或选择 DDL 建表语句。"
        case .noCreateTableFound:
            return "未检测到有效的 CREATE TABLE 语句。"
        case let .invalidSyntax(detail):
            return "DDL 解析失败：\(detail)"
        }
    }
}

struct DDLImporter: Sendable {
    func parse(_ ddl: String) throws -> DDLImportResult {
        let cleaned = stripComments(ddl).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw DDLImportError.emptyInput }

        let statements = splitStatements(cleaned)
        var tables: [ImportedTable] = []
        var relationships: [TableRelationship] = []

        for statement in statements {
            let trimmed = statement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let parsed = try parseCreateTable(trimmed) {
                tables.append(parsed.table)
                relationships.append(contentsOf: parsed.relationships)
            }
        }

        guard !tables.isEmpty else {
            throw DDLImportError.noCreateTableFound
        }

        return DDLImportResult(tables: tables, suggestedRelationships: relationships)
    }

    private func parseCreateTable(_ statement: String) throws -> (table: ImportedTable, relationships: [TableRelationship])? {
        let upper = statement.uppercased()
        guard upper.hasPrefix("CREATE") else { return nil }

        // Find CREATE [TEMPORARY] TABLE [IF NOT EXISTS] <name> ( ... )
        guard let tableRange = statement.range(of: #"(?i)^CREATE\s+(?:TEMP(?:ORARY)?\s+)?TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?"#, options: .regularExpression) else {
            return nil
        }

        let afterTableKeyword = statement[tableRange.upperBound...]
        guard let openParenIdx = afterTableKeyword.firstIndex(of: "(") else {
            throw DDLImportError.invalidSyntax("CREATE TABLE 缺少左括号 '('。")
        }

        let rawTableName = String(afterTableKeyword[..<openParenIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        let tableName = unquoteIdentifier(rawTableName.components(separatedBy: ".").last ?? rawTableName)
        guard !tableName.isEmpty else {
            throw DDLImportError.invalidSyntax("无法识别表名。")
        }

        // Find matching closing paren
        var depth = 0
        var closeParenIdx: String.Index?
        var quote: Character?
        var idx = openParenIdx
        while idx < statement.endIndex {
            let c = statement[idx]
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "'" || c == "\"" || c == "`" {
                quote = c
            } else if c == "(" {
                depth += 1
            } else if c == ")" {
                depth -= 1
                if depth == 0 {
                    closeParenIdx = idx
                    break
                }
            }
            idx = statement.index(after: idx)
        }

        guard let closeParenIdx else {
            throw DDLImportError.invalidSyntax("表 \(tableName) 的括号未闭合。")
        }

        let bodyStart = statement.index(after: openParenIdx)
        let body = String(statement[bodyStart..<closeParenIdx])
        let items = splitTopLevelComma(body)

        var columns: [CSVColumn] = []
        var relationships: [TableRelationship] = []

        for item in items {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let upperItem = trimmed.uppercased()
            if upperItem.hasPrefix("FOREIGN KEY") || upperItem.hasPrefix("CONSTRAINT") {
                if let fk = parseForeignKeyConstraint(trimmed, sourceTable: tableName) {
                    relationships.append(fk)
                }
                continue
            }

            let constraintPrefixes = ["PRIMARY KEY", "UNIQUE", "KEY ", "INDEX ", "CHECK", "FULLTEXT", "SPATIAL"]
            if constraintPrefixes.contains(where: { upperItem.hasPrefix($0) }) {
                continue
            }

            let parts = splitWhitespaceRespectingParensAndQuotes(trimmed)
            guard parts.count >= 2 else {
                throw DDLImportError.invalidSyntax("表 \(tableName) 中存在无效字段定义：\(trimmed)")
            }

            let colName = unquoteIdentifier(parts[0])
            let colType = mapSQLType(parts[1])
            columns.append(CSVColumn(name: colName, inferredType: colType))

            // Check inline REFERENCES target_table(target_col)
            if let fk = parseInlineReferences(trimmed, sourceTable: tableName, sourceColumn: colName) {
                relationships.append(fk)
            }
        }

        guard !columns.isEmpty else {
            throw DDLImportError.invalidSyntax("表 \(tableName) 未包含任何字段。")
        }

        return (ImportedTable(name: tableName, columns: columns, rows: []), relationships)
    }

    private func parseForeignKeyConstraint(_ clause: String, sourceTable: String) -> TableRelationship? {
        let pattern = #"(?i)FOREIGN\s+KEY\s*\(\s*([`"\w]+)\s*\)\s*REFERENCES\s+([`"\w\.]+)\s*\(\s*([`"\w]+)\s*\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: clause, range: NSRange(clause.startIndex..., in: clause)),
              match.numberOfRanges == 4,
              let srcColRange = Range(match.range(at: 1), in: clause),
              let tgtTableRange = Range(match.range(at: 2), in: clause),
              let tgtColRange = Range(match.range(at: 3), in: clause) else {
            return nil
        }

        let srcCol = unquoteIdentifier(String(clause[srcColRange]))
        let rawTgtTable = String(clause[tgtTableRange])
        let tgtTable = unquoteIdentifier(rawTgtTable.components(separatedBy: ".").last ?? rawTgtTable)
        let tgtCol = unquoteIdentifier(String(clause[tgtColRange]))
        return TableRelationship(
            sourceTableName: tgtTable,
            sourceColumnName: tgtCol,
            targetTableName: sourceTable,
            targetColumnName: srcCol,
            type: .oneToMany
        )
    }

    private func parseInlineReferences(_ clause: String, sourceTable: String, sourceColumn: String) -> TableRelationship? {
        let pattern = #"(?i)REFERENCES\s+([`"\w\.]+)\s*\(\s*([`"\w]+)\s*\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: clause, range: NSRange(clause.startIndex..., in: clause)),
              match.numberOfRanges == 3,
              let tgtTableRange = Range(match.range(at: 1), in: clause),
              let tgtColRange = Range(match.range(at: 2), in: clause) else {
            return nil
        }
        let rawTgtTable = String(clause[tgtTableRange])
        let tgtTable = unquoteIdentifier(rawTgtTable.components(separatedBy: ".").last ?? rawTgtTable)
        let tgtCol = unquoteIdentifier(String(clause[tgtColRange]))
        return TableRelationship(
            sourceTableName: tgtTable,
            sourceColumnName: tgtCol,
            targetTableName: sourceTable,
            targetColumnName: sourceColumn,
            type: .oneToMany
        )
    }

    private func mapSQLType(_ rawType: String) -> CSVColumnType {
        let base = rawType.split(separator: "(").first.map(String.init)?.uppercased() ?? rawType.uppercased()
        switch base {
        case "INT", "INTEGER", "BIGINT", "SMALLINT", "TINYINT", "MEDIUMINT", "SERIAL", "BIGSERIAL", "SMALLSERIAL", "INT2", "INT4", "INT8":
            return .integer
        case "DECIMAL", "NUMERIC", "FLOAT", "DOUBLE", "REAL", "FLOAT4", "FLOAT8", "NUMBER":
            return .decimal
        case "BOOL", "BOOLEAN", "BIT":
            return .boolean
        default:
            return .text
        }
    }

    private func unquoteIdentifier(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmed.hasPrefix("`") && trimmed.hasSuffix("`")) ||
           (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"")) {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private func stripComments(_ sql: String) -> String {
        var result = ""
        let chars = Array(sql)
        var i = 0
        var quote: Character?
        while i < chars.count {
            let c = chars[i]
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            if let q = quote {
                result.append(c)
                if c == q { quote = nil }
                i += 1
                continue
            }
            if c == "'" || c == "\"" || c == "`" {
                quote = c
                result.append(c)
                i += 1
                continue
            }
            if c == "-", next == "-" {
                i += 2
                while i < chars.count, chars[i] != "\n", chars[i] != "\r" { i += 1 }
                continue
            }
            if c == "/", next == "*" {
                i += 2
                while i + 1 < chars.count, !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i += 2
                continue
            }
            result.append(c)
            i += 1
        }
        return result
    }

    private func splitStatements(_ sql: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var quote: Character?
        for c in sql {
            if let q = quote {
                current.append(c)
                if c == q { quote = nil }
            } else if c == "'" || c == "\"" || c == "`" {
                quote = c
                current.append(c)
            } else if c == ";" {
                parts.append(current)
                current = ""
            } else {
                current.append(c)
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(current)
        }
        return parts
    }

    private func splitTopLevelComma(_ body: String) -> [String] {
        var items: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        for c in body {
            if let q = quote {
                current.append(c)
                if c == q { quote = nil }
            } else if c == "'" || c == "\"" || c == "`" {
                quote = c
                current.append(c)
            } else if c == "(" {
                depth += 1
                current.append(c)
            } else if c == ")" {
                depth = max(0, depth - 1)
                current.append(c)
            } else if c == ",", depth == 0 {
                items.append(current)
                current = ""
            } else {
                current.append(c)
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(current)
        }
        return items
    }

    private func splitWhitespaceRespectingParensAndQuotes(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        for c in text {
            if let q = quote {
                current.append(c)
                if c == q { quote = nil }
            } else if c == "'" || c == "\"" || c == "`" {
                quote = c
                current.append(c)
            } else if c == "(" {
                depth += 1
                current.append(c)
            } else if c == ")" {
                depth = max(0, depth - 1)
                current.append(c)
            } else if c.isWhitespace, depth == 0 {
                if !current.isEmpty {
                    parts.append(current)
                    current = ""
                }
            } else {
                current.append(c)
            }
        }
        if !current.isEmpty {
            parts.append(current)
        }
        return parts
    }
}
