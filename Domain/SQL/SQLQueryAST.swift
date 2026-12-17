import Foundation

enum SQLJoinTypeAST: Equatable, Sendable {
    case inner
    case left
}

struct SQLTableRefAST: Equatable, Sendable {
    let name: String
    let alias: String?
    let range: SQLSourceRange
}

struct SQLJoinClauseAST: Equatable, Sendable {
    let type: SQLJoinTypeAST
    let table: SQLTableRefAST
    let condition: SQLExprAST
    let conditionText: String
    let range: SQLSourceRange
}

enum SQLAggregateFuncAST: String, Equatable, Sendable {
    case count = "COUNT"
    case sum = "SUM"
    case avg = "AVG"
    case min = "MIN"
    case max = "MAX"
}

struct SQLSelectItemAST: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case star(tableQualifier: String?)
        case column(qualifier: String?, name: String)
        case aggregate(funcName: SQLAggregateFuncAST, isStar: Bool, qualifier: String?, columnName: String?)
        case constant(SQLExprAST)
    }

    let kind: Kind
    let alias: String?
}

struct SQLGroupKeyAST: Equatable, Sendable {
    let qualifier: String?
    let name: String
}

struct SQLOrderItemAST: Equatable, Sendable {
    let qualifier: String?
    let name: String
    let ascending: Bool
}

indirect enum SQLExprAST: Equatable, Sendable {
    case column(qualifier: String?, name: String)
    case aggregate(funcName: SQLAggregateFuncAST, isStar: Bool, qualifier: String?, columnName: String?)
    case number(Double, raw: String)
    case string(String)
    case bool(Bool)
    case null
    case isNull(SQLExprAST, negated: Bool)
    case comparison(lhs: SQLExprAST, op: String, rhs: SQLExprAST)
    case and(SQLExprAST, SQLExprAST)
    case or(SQLExprAST, SQLExprAST)
    case not(SQLExprAST)
    case inList(expr: SQLExprAST, values: [SQLExprAST], negated: Bool)
    case inSubquery(expr: SQLExprAST, subquery: SQLSelectQueryAST, negated: Bool)
    case exists(subquery: SQLSelectQueryAST)
}

struct SQLWhereClauseAST: Equatable, Sendable {
    let expr: SQLExprAST
    let text: String
    let range: SQLSourceRange
}

struct SQLGroupByClauseAST: Equatable, Sendable {
    let keys: [SQLGroupKeyAST]
    let text: String
    let range: SQLSourceRange
}

struct SQLHavingClauseAST: Equatable, Sendable {
    let expr: SQLExprAST
    let text: String
    let range: SQLSourceRange
}

struct SQLOrderByClauseAST: Equatable, Sendable {
    let items: [SQLOrderItemAST]
    let text: String
    let range: SQLSourceRange
}

struct SQLLimitClauseAST: Equatable, Sendable {
    let count: Int
    let range: SQLSourceRange
}

struct SQLSelectQueryAST: Equatable, Sendable {
    let isDistinct: Bool
    let selectItems: [SQLSelectItemAST]
    let selectRange: SQLSourceRange
    let fromTable: SQLTableRefAST
    let fromRange: SQLSourceRange
    let joins: [SQLJoinClauseAST]
    let whereClause: SQLWhereClauseAST?
    let groupBy: SQLGroupByClauseAST?
    let havingClause: SQLHavingClauseAST?
    let orderBy: SQLOrderByClauseAST?
    let limit: SQLLimitClauseAST?
}

struct SQLCTEDefinitionAST: Equatable, Sendable {
    let name: String
    let query: SQLSelectQueryAST
    let range: SQLSourceRange
}

struct SQLWithQueryAST: Equatable, Sendable {
    let isRecursive: Bool
    let ctes: [SQLCTEDefinitionAST]
    let mainQuery: SQLSelectQueryAST
}

enum SQLQueryAST: Equatable, Sendable {
    case select(SQLSelectQueryAST)
    case with(SQLWithQueryAST)
    case unsupportedForTeaching(status: TeachingAnalysisStatus, reason: String)
}
