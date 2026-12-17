import Foundation

protocol SQLTeachingEngineProtocol: Sendable {
    func analyze(
        sql: String,
        dialect: SQLDialect,
        tables: [ImportedTable],
        actualResult: QueryResult?
    ) -> TeachingAnalysisResult
}

struct SQLTeachingEngine: SQLTeachingEngineProtocol {
    private let parser: SQLParserService

    init(parser: SQLParserService = SwiftSQLParserService()) {
        self.parser = parser
    }

    func analyze(
        sql: String,
        dialect: SQLDialect = .auto,
        tables: [ImportedTable],
        actualResult: QueryResult? = nil
    ) -> TeachingAnalysisResult {
        let parseResult = parser.parse(sql, dialect: dialect)
        guard case .supported = parseResult.status, let normalized = parseResult.normalizedSQL else {
            let reason: String
            if case let .unsupported(message) = parseResult.status {
                reason = message
            } else {
                reason = "当前 SQL 暂不支持教学分析。"
            }
            return unsupportedResult(dialect: dialect, reason: reason)
        }

        guard let queryAST = parseResult.queryAST else {
            return unsupportedResult(
                dialect: dialect,
                status: .unsupported,
                reason: "当前 SQL 解析器未生成教学 AST。"
            )
        }

        do {
            switch queryAST {
            case let .select(selectAST):
                return try simulate(ast: selectAST, dialect: dialect, tables: tables, actualResult: actualResult)
            case let .with(withAST):
                return try simulateWithCTE(
                    withAST: withAST,
                    dialect: dialect,
                    tables: tables,
                    actualResult: actualResult
                )
            case let .unsupportedForTeaching(status, reason):
                return unsupportedResult(dialect: dialect, status: status, reason: reason)
            }
        } catch let error as TeachingAnalysisDegradation {
            return unsupportedResult(dialect: dialect, status: error.status, reason: error.reason)
        } catch {
            return unsupportedResult(
                dialect: dialect,
                status: .partial,
                reason: "当前 SQL 结构暂不支持动态教学模拟：\(error.localizedDescription)"
            )
        }
    }

    // MARK: - Verification

    static func verify(
        simulated: QueryResult,
        against actual: QueryResult,
        ordered: Bool
    ) -> TeachingVerificationStatus {
        guard simulated.columns.count == actual.columns.count else {
            return .mismatch(
                reason: "列数不一致：模拟器 \(simulated.columns.count) 列，DuckDB \(actual.columns.count) 列。"
            )
        }
        guard simulated.columns == actual.columns else {
            return .mismatch(
                reason: "列名不一致：模拟器 \(simulated.columns.joined(separator: ", "))，DuckDB \(actual.columns.joined(separator: ", "))。"
            )
        }
        guard simulated.rows.count == actual.rows.count else {
            return .mismatch(
                reason: "行数不一致：模拟器 \(simulated.rows.count) 行，DuckDB \(actual.rows.count) 行。"
            )
        }

        if ordered {
            for index in simulated.rows.indices where simulated.rows[index] != actual.rows[index] {
                return .mismatch(reason: "第 \(index + 1) 行排序结果与 DuckDB 不一致。")
            }
            return .verifiedConsistent
        }

        let simBag = Dictionary(grouping: simulated.rows, by: { $0 }).mapValues(\.count)
        let actualBag = Dictionary(grouping: actual.rows, by: { $0 }).mapValues(\.count)
        guard simBag == actualBag else {
            return .mismatch(reason: "结果行集合与 DuckDB 不一致。")
        }
        return .verifiedConsistent
    }

    private func unsupportedResult(
        dialect: SQLDialect,
        status: TeachingAnalysisStatus = .unsupported,
        reason: String
    ) -> TeachingAnalysisResult {
        let step = TeachingStep(
            id: "step_001",
            operation: .select,
            sqlRange: nil,
            inputRelationIDs: [],
            outputRelationID: nil,
            condition: nil,
            explanation: reason,
            simulationStatus: .unsupported,
            statusReason: reason,
            events: []
        )
        let plan = TeachingPlan(
            analysisStatus: status,
            sourceDialect: dialect,
            executionDialect: .auto,
            steps: [step]
        )
        return TeachingAnalysisResult(
            plan: plan,
            relationsByID: [:],
            simulatedResult: nil,
            verificationStatus: .notApplicable(reason: reason)
        )
    }
}

// MARK: - Degradation Error

private struct TeachingAnalysisDegradation: Error {
    let status: TeachingAnalysisStatus
    let reason: String
}

// MARK: - Domain AST Aliases

private typealias JoinTypeAST = SQLJoinTypeAST
private typealias TableRefAST = SQLTableRefAST
private typealias JoinClauseAST = SQLJoinClauseAST
private typealias AggregateFuncAST = SQLAggregateFuncAST
private typealias SelectItemAST = SQLSelectItemAST
private typealias GroupKeyAST = SQLGroupKeyAST
private typealias OrderItemAST = SQLOrderItemAST
private typealias ExprAST = SQLExprAST
private typealias SelectQueryAST = SQLSelectQueryAST

// MARK: - Simulator Runtime

private struct ColumnMeta {
    let tableName: String
    let alias: String?
    let name: String
    let type: CSVColumnType
}

private struct WorkingRelation {
    var columnMetas: [ColumnMeta]
    var rows: [TeachingRow]

    var columnNames: [String] { columnMetas.map(\.name) }

    func resolveColumnIndex(qualifier: String?, name: String) throws -> Int {
        let matches: [Int]
        if let qualifier {
            matches = columnMetas.indices.filter { idx in
                let meta = columnMetas[idx]
                let tableMatch = meta.tableName.caseInsensitiveCompare(qualifier) == .orderedSame
                let aliasMatch = meta.alias?.caseInsensitiveCompare(qualifier) == .orderedSame
                let colMatch = meta.name.caseInsensitiveCompare(name) == .orderedSame
                return (tableMatch || aliasMatch) && colMatch
            }
        } else {
            matches = columnMetas.indices.filter {
                columnMetas[$0].name.caseInsensitiveCompare(name) == .orderedSame
            }
        }

        if matches.isEmpty {
            let ref = qualifier.map { "\($0).\(name)" } ?? name
            throw TeachingAnalysisDegradation(status: .partial, reason: "无法解析字段引用：\(ref)。")
        }
        if matches.count > 1 {
            let ref = qualifier.map { "\($0).\(name)" } ?? name
            throw TeachingAnalysisDegradation(status: .partial, reason: "字段引用存在歧义：\(ref)。")
        }
        return matches[0]
    }

    func snapshot(id: String, name: String) -> TeachingRelationSnapshot {
        TeachingRelationSnapshot(id: id, name: name, columns: columnNames, rows: rows)
    }
}

private enum EvalValue {
    case null
    case number(Double, raw: String)
    case text(String)
    case bool(Bool)
}

private enum TriBool {
    case `true`
    case `false`
    case unknown
}

private extension SQLTeachingEngine {
    func simulate(
        ast: SelectQueryAST,
        dialect: SQLDialect,
        tables: [ImportedTable],
        actualResult: QueryResult?,
        outerBindings: [(meta: ColumnMeta, value: String?)] = []
    ) throws -> TeachingAnalysisResult {
        var relationsByID: [String: TeachingRelationSnapshot] = [:]
        var steps: [TeachingStep] = []
        var stepCounter = 0
        var eventCounter = 0

        func nextStepID() -> String {
            stepCounter += 1
            return String(format: "step_%03d", stepCounter)
        }

        func nextEventID() -> String {
            eventCounter += 1
            return String(format: "event_%04d", eventCounter)
        }

        func loadWorkingTable(_ ref: TableRefAST) throws -> (working: WorkingRelation, snapshotID: String) {
            guard let table = tables.first(where: { $0.name.caseInsensitiveCompare(ref.name) == .orderedSame }) else {
                throw TeachingAnalysisDegradation(status: .partial, reason: "未找到数据表：\(ref.name)。")
            }
            let metas = table.columns.map {
                ColumnMeta(tableName: table.name, alias: ref.alias, name: $0.name, type: $0.inferredType)
            }
            let rows: [TeachingRow] = table.rows.enumerated().map { idx, rowValues in
                let rowID = "\(table.name):\(idx + 1)"
                let normalizedValues: [String?] = rowValues.enumerated().map { colIdx, raw in
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty { return nil }
                    if colIdx < table.columns.count, table.columns[colIdx].inferredType == .boolean {
                        return trimmed.lowercased() == "true" ? "true" : "false"
                    }
                    return raw
                }
                return TeachingRow(id: rowID, values: normalizedValues, sourceRowIDs: [rowID])
            }
            let working = WorkingRelation(columnMetas: metas, rows: rows)
            let snapID = "table:\(table.name)"
            relationsByID[snapID] = working.snapshot(id: snapID, name: table.name)
            return (working, snapID)
        }

        // 1. FROM
        let (baseWorking, baseSnapID) = try loadWorkingTable(ast.fromTable)
        var current = baseWorking
        var currentRelationID = baseSnapID

        let fromStepID = nextStepID()
        let fromOutID = "relation_\(stepCounter)"
        relationsByID[fromOutID] = current.snapshot(id: fromOutID, name: ast.fromTable.alias ?? ast.fromTable.name)
        let fromEvents = current.rows.map { row in
            TeachingEvent(
                id: nextEventID(),
                type: .rowRead,
                stepID: fromStepID,
                leftRowIDs: [row.id],
                rightRowIDs: [],
                outputRowID: row.id
            )
        }
        steps.append(
            TeachingStep(
                id: fromStepID,
                operation: .from,
                sqlRange: ast.fromRange,
                inputRelationIDs: [baseSnapID],
                outputRelationID: fromOutID,
                condition: ast.fromTable.name,
                explanation: "读取基表 \(ast.fromTable.name)（共 \(current.rows.count) 行）。",
                simulationStatus: .supported,
                statusReason: nil,
                events: fromEvents
            )
        )
        currentRelationID = fromOutID

        // 2. JOINs
        for join in ast.joins {
            let (rightWorking, rightSnapID) = try loadWorkingTable(join.table)
            let stepID = nextStepID()
            let outID = "relation_\(stepCounter)"

            let combinedMetas = current.columnMetas + rightWorking.columnMetas
            let emptyRightValues: [String?] = Array(repeating: nil, count: rightWorking.columnMetas.count)
            var joinedRows: [TeachingRow] = []
            var joinEvents: [TeachingEvent] = []
            var outRowIndex = 0

            for leftRow in current.rows {
                var matchedAny = false
                for rightRow in rightWorking.rows {
                    let combinedRow = TeachingRow(
                        id: "\(stepID):probe",
                        values: leftRow.values + rightRow.values,
                        sourceRowIDs: leftRow.sourceRowIDs + rightRow.sourceRowIDs
                    )
                    let probeRelation = WorkingRelation(columnMetas: combinedMetas, rows: [combinedRow])
                    if try evalPredicate(join.condition, relation: probeRelation, row: combinedRow, tables: tables, outerBindings: outerBindings) == .true {
                        matchedAny = true
                        outRowIndex += 1
                        let outRowID = "\(stepID):row_\(outRowIndex)"
                        joinedRows.append(
                            TeachingRow(
                                id: outRowID,
                                values: combinedRow.values,
                                sourceRowIDs: combinedRow.sourceRowIDs
                            )
                        )
                        joinEvents.append(
                            TeachingEvent(
                                id: nextEventID(),
                                type: .joinMatch,
                                stepID: stepID,
                                leftRowIDs: [leftRow.id],
                                rightRowIDs: [rightRow.id],
                                outputRowID: outRowID
                            )
                        )
                    }
                }

                if !matchedAny {
                    switch join.type {
                    case .inner:
                        joinEvents.append(
                            TeachingEvent(
                                id: nextEventID(),
                                type: .joinNoMatch,
                                stepID: stepID,
                                leftRowIDs: [leftRow.id],
                                rightRowIDs: [],
                                outputRowID: nil
                            )
                        )
                    case .left:
                        outRowIndex += 1
                        let outRowID = "\(stepID):row_\(outRowIndex)"
                        joinedRows.append(
                            TeachingRow(
                                id: outRowID,
                                values: leftRow.values + emptyRightValues,
                                sourceRowIDs: leftRow.sourceRowIDs
                            )
                        )
                        joinEvents.append(
                            TeachingEvent(
                                id: nextEventID(),
                                type: .nullExtended,
                                stepID: stepID,
                                leftRowIDs: [leftRow.id],
                                rightRowIDs: [],
                                outputRowID: outRowID
                            )
                        )
                    }
                }
            }

            current = WorkingRelation(columnMetas: combinedMetas, rows: joinedRows)
            relationsByID[outID] = current.snapshot(id: outID, name: "JOIN 结果")
            let op: TeachingOperation = join.type == .inner ? .innerJoin : .leftJoin
            let explanation = join.type == .inner
                ? "按 \(join.conditionText) 执行 INNER JOIN，保留匹配行（\(joinedRows.count) 行）。"
                : "按 \(join.conditionText) 执行 LEFT JOIN，保留左表全部行，未匹配行右侧补 NULL（\(joinedRows.count) 行）。"

            steps.append(
                TeachingStep(
                    id: stepID,
                    operation: op,
                    sqlRange: join.range,
                    inputRelationIDs: [currentRelationID, rightSnapID],
                    outputRelationID: outID,
                    condition: join.conditionText,
                    explanation: explanation,
                    simulationStatus: .supported,
                    statusReason: nil,
                    events: joinEvents
                )
            )
            currentRelationID = outID
        }

        // 3. WHERE
        if let whereClause = ast.whereClause {
            let stepID = nextStepID()
            let outID = "relation_\(stepCounter)"
            var keptRows: [TeachingRow] = []
            var whereEvents: [TeachingEvent] = []

            for row in current.rows {
                if try evalPredicate(whereClause.expr, relation: current, row: row, tables: tables, outerBindings: outerBindings) == .true {
                    keptRows.append(row)
                } else {
                    whereEvents.append(
                        TeachingEvent(
                            id: nextEventID(),
                            type: .rowFiltered,
                            stepID: stepID,
                            leftRowIDs: [row.id],
                            rightRowIDs: [],
                            outputRowID: nil
                        )
                    )
                }
            }

            current = WorkingRelation(columnMetas: current.columnMetas, rows: keptRows)
            relationsByID[outID] = current.snapshot(id: outID, name: "WHERE 过滤后")
            steps.append(
                TeachingStep(
                    id: stepID,
                    operation: .where,
                    sqlRange: whereClause.range,
                    inputRelationIDs: [currentRelationID],
                    outputRelationID: outID,
                    condition: whereClause.text,
                    explanation: "按条件 \(whereClause.text) 过滤，保留 \(keptRows.count) 行。",
                    simulationStatus: .supported,
                    statusReason: nil,
                    events: whereEvents
                )
            )
            currentRelationID = outID
        }

        // 4. GROUP BY / Aggregates / HAVING
        let hasSelectAggregates = ast.selectItems.contains {
            if case .aggregate = $0.kind { return true }
            return false
        }
        let isGroupedQuery = ast.groupBy != nil || ast.havingClause != nil || hasSelectAggregates

        struct GroupBucket {
            let groupID: String
            let keyValues: [String?]
            var memberRows: [TeachingRow]
        }

        var activeGroups: [GroupBucket] = []

        if isGroupedQuery {
            let groupStepID = nextStepID()
            let groupOutID = "relation_\(stepCounter)"
            var groupEvents: [TeachingEvent] = []

            let keyColumnIndices: [Int]
            let keyMetas: [ColumnMeta]
            if let groupBy = ast.groupBy {
                keyColumnIndices = try groupBy.keys.map { key in
                    try current.resolveColumnIndex(qualifier: key.qualifier, name: key.name)
                }
                keyMetas = keyColumnIndices.map { current.columnMetas[$0] }
            } else {
                keyColumnIndices = []
                keyMetas = []
            }

            if keyColumnIndices.isEmpty {
                // Global aggregate (e.g. SELECT COUNT(*) FROM employees)
                let gid = "\(groupStepID):group_1"
                groupEvents.append(
                    TeachingEvent(
                        id: nextEventID(),
                        type: .groupCreated,
                        stepID: groupStepID,
                        leftRowIDs: [],
                        rightRowIDs: [],
                        outputRowID: gid
                    )
                )
                for row in current.rows {
                    groupEvents.append(
                        TeachingEvent(
                            id: nextEventID(),
                            type: .rowAddedToGroup,
                            stepID: groupStepID,
                            leftRowIDs: [row.id],
                            rightRowIDs: [],
                            outputRowID: gid
                        )
                    )
                }
                activeGroups = [GroupBucket(groupID: gid, keyValues: [], memberRows: current.rows)]
            } else {
                var keyToBucketIndex: [[String?]: Int] = [:]
                for row in current.rows {
                    let keyVals = keyColumnIndices.map { row.values[$0] }
                    if let existingIdx = keyToBucketIndex[keyVals] {
                        activeGroups[existingIdx].memberRows.append(row)
                        let gid = activeGroups[existingIdx].groupID
                        groupEvents.append(
                            TeachingEvent(
                                id: nextEventID(),
                                type: .rowAddedToGroup,
                                stepID: groupStepID,
                                leftRowIDs: [row.id],
                                rightRowIDs: [],
                                outputRowID: gid
                            )
                        )
                    } else {
                        let gid = "\(groupStepID):group_\(activeGroups.count + 1)"
                        keyToBucketIndex[keyVals] = activeGroups.count
                        activeGroups.append(GroupBucket(groupID: gid, keyValues: keyVals, memberRows: [row]))
                        groupEvents.append(
                            TeachingEvent(
                                id: nextEventID(),
                                type: .groupCreated,
                                stepID: groupStepID,
                                leftRowIDs: [row.id],
                                rightRowIDs: [],
                                outputRowID: gid
                            )
                        )
                        groupEvents.append(
                            TeachingEvent(
                                id: nextEventID(),
                                type: .rowAddedToGroup,
                                stepID: groupStepID,
                                leftRowIDs: [row.id],
                                rightRowIDs: [],
                                outputRowID: gid
                            )
                        )
                    }
                }
            }

            // Build group summary snapshot for GROUP BY step
            let groupSummaryMetas = keyMetas + [
                ColumnMeta(tableName: "__group", alias: nil, name: "group_size", type: .integer)
            ]
            let groupSummaryRows = activeGroups.map { bucket in
                TeachingRow(
                    id: bucket.groupID,
                    values: bucket.keyValues + [String(bucket.memberRows.count)],
                    sourceRowIDs: bucket.memberRows.flatMap(\.sourceRowIDs)
                )
            }
            let groupSummaryRelation = WorkingRelation(columnMetas: groupSummaryMetas, rows: groupSummaryRows)
            relationsByID[groupOutID] = groupSummaryRelation.snapshot(id: groupOutID, name: "GROUP BY 分组")

            if let groupBy = ast.groupBy {
                steps.append(
                    TeachingStep(
                        id: groupStepID,
                        operation: .groupBy,
                        sqlRange: groupBy.range,
                        inputRelationIDs: [currentRelationID],
                        outputRelationID: groupOutID,
                        condition: groupBy.text,
                        explanation: "按 \(groupBy.text) 分组，共形成 \(activeGroups.count) 个分组（NULL 独立成组）。",
                        simulationStatus: .supported,
                        statusReason: nil,
                        events: groupEvents
                    )
                )
            } else {
                steps.append(
                    TeachingStep(
                        id: groupStepID,
                        operation: .groupBy,
                        sqlRange: nil,
                        inputRelationIDs: [currentRelationID],
                        outputRelationID: groupOutID,
                        condition: "全局聚合",
                        explanation: "未指定 GROUP BY，将全部 \(current.rows.count) 行视为 1 个分组进行聚合。",
                        simulationStatus: .supported,
                        statusReason: nil,
                        events: groupEvents
                    )
                )
            }
            currentRelationID = groupOutID

            // 4b. HAVING
            if let having = ast.havingClause {
                let havingStepID = nextStepID()
                let havingOutID = "relation_\(stepCounter)"
                var keptGroups: [GroupBucket] = []
                var havingEvents: [TeachingEvent] = []

                for bucket in activeGroups {
                    if try evalGroupPredicate(having.expr, baseRelation: current, groupRows: bucket.memberRows, keyColumns: keyColumnIndices, keyValues: bucket.keyValues) == .true {
                        keptGroups.append(bucket)
                    } else {
                        havingEvents.append(
                            TeachingEvent(
                                id: nextEventID(),
                                type: .groupFiltered,
                                stepID: havingStepID,
                                leftRowIDs: [bucket.groupID],
                                rightRowIDs: [],
                                outputRowID: nil
                            )
                        )
                    }
                }

                activeGroups = keptGroups
                let keptSummaryRows = activeGroups.map { bucket in
                    TeachingRow(
                        id: bucket.groupID,
                        values: bucket.keyValues + [String(bucket.memberRows.count)],
                        sourceRowIDs: bucket.memberRows.flatMap(\.sourceRowIDs)
                    )
                }
                let keptSummaryRelation = WorkingRelation(columnMetas: groupSummaryMetas, rows: keptSummaryRows)
                relationsByID[havingOutID] = keptSummaryRelation.snapshot(id: havingOutID, name: "HAVING 过滤后")

                steps.append(
                    TeachingStep(
                        id: havingStepID,
                        operation: .having,
                        sqlRange: having.range,
                        inputRelationIDs: [currentRelationID],
                        outputRelationID: havingOutID,
                        condition: having.text,
                        explanation: "按条件 \(having.text) 过滤分组，保留 \(activeGroups.count) 个分组。",
                        simulationStatus: .supported,
                        statusReason: nil,
                        events: havingEvents
                    )
                )
                currentRelationID = havingOutID
            }
        }

        // 5. SELECT (Projection)
        let selectStepID = nextStepID()
        let selectOutID = "relation_\(stepCounter)"
        let preSelectRelation = current
        var finalColumnNames: [String] = []
        var projectedMetas: [ColumnMeta] = []
        var projectedRows: [TeachingRow] = []

        if isGroupedQuery {
            var rawOutputNames: [String] = []
            var itemTypes: [CSVColumnType] = []

            for item in ast.selectItems {
                switch item.kind {
                case .star:
                    throw TeachingAnalysisDegradation(status: .partial, reason: "分组查询暂不支持 SELECT *。")
                case let .constant(expr):
                    let eval = try evalConstantExpr(expr)
                    let colType: CSVColumnType
                    switch eval {
                    case let .number(d, _): colType = d.rounded() == d ? .integer : .decimal
                    case .bool: colType = .boolean
                    case .text, .null: colType = .text
                    }
                    rawOutputNames.append(item.alias ?? "expr")
                    itemTypes.append(colType)
                case let .column(qualifier, name):
                    let idx = try current.resolveColumnIndex(qualifier: qualifier, name: name)
                    let isInGroupBy = ast.groupBy?.keys.contains(where: { key in
                        (try? current.resolveColumnIndex(qualifier: key.qualifier, name: key.name)) == idx
                    }) ?? false
                    guard isInGroupBy else {
                        let ref = qualifier.map { "\($0).\(name)" } ?? name
                        throw TeachingAnalysisDegradation(status: .partial, reason: "字段 \(ref) 未出现在 GROUP BY 中。")
                    }
                    rawOutputNames.append(item.alias ?? current.columnMetas[idx].name)
                    itemTypes.append(current.columnMetas[idx].type)
                case let .aggregate(funcName, isStar, qualifier, colName):
                    let defaultName: String
                    let outType: CSVColumnType
                    if isStar {
                        defaultName = "count_star()"
                        outType = .integer
                    } else if let colName {
                        let idx = try current.resolveColumnIndex(qualifier: qualifier, name: colName)
                        defaultName = "\(funcName.rawValue.lowercased())(\(current.columnMetas[idx].name))"
                        switch funcName {
                        case .count: outType = .integer
                        case .avg: outType = .decimal
                        case .sum: outType = current.columnMetas[idx].type == .integer ? .integer : .decimal
                        case .min, .max: outType = current.columnMetas[idx].type
                        }
                    } else {
                        defaultName = funcName.rawValue.lowercased()
                        outType = .decimal
                    }
                    rawOutputNames.append(item.alias ?? defaultName)
                    itemTypes.append(outType)
                }
            }

            var seenNameCounts: [String: Int] = [:]
            finalColumnNames = rawOutputNames.map { baseName in
                let count = seenNameCounts[baseName, default: 0]
                seenNameCounts[baseName] = count + 1
                return count == 0 ? baseName : "\(baseName)_\(count)"
            }
            projectedMetas = finalColumnNames.enumerated().map { offset, name in
                ColumnMeta(tableName: "__select", alias: nil, name: name, type: itemTypes[offset])
            }

            projectedRows = try activeGroups.map { bucket in
                let values: [String?] = try ast.selectItems.map { item in
                    switch item.kind {
                    case .star:
                        return nil
                    case let .column(qualifier, name):
                        let idx = try current.resolveColumnIndex(qualifier: qualifier, name: name)
                        return bucket.memberRows.first?.values[idx]
                    case let .aggregate(funcName, isStar, qualifier, colName):
                        let eval = try evalAggregate(
                            funcName: funcName,
                            isStar: isStar,
                            qualifier: qualifier,
                            columnName: colName,
                            relation: current,
                            rows: bucket.memberRows
                        )
                        return evalValueToString(eval)
                    case let .constant(expr):
                        let eval = try evalConstantExpr(expr)
                        return evalValueToString(eval)
                    }
                }
                return TeachingRow(
                    id: bucket.groupID,
                    values: values,
                    sourceRowIDs: bucket.memberRows.flatMap(\.sourceRowIDs)
                )
            }
        } else {
            enum ProjectionSource {
                case column(Int)
                case constant(value: String?, type: CSVColumnType)
            }
            var projectionSources: [ProjectionSource] = []
            var rawOutputNames: [String] = []
            for item in ast.selectItems {
                switch item.kind {
                case let .star(qualifier):
                    if let qualifier {
                        let indices = current.columnMetas.indices.filter {
                            current.columnMetas[$0].tableName.caseInsensitiveCompare(qualifier) == .orderedSame ||
                            current.columnMetas[$0].alias?.caseInsensitiveCompare(qualifier) == .orderedSame
                        }
                        guard !indices.isEmpty else {
                            throw TeachingAnalysisDegradation(status: .partial, reason: "无法解析 \(qualifier).*。")
                        }
                        for idx in indices {
                            projectionSources.append(.column(idx))
                            rawOutputNames.append(current.columnMetas[idx].name)
                        }
                    } else {
                        for idx in current.columnMetas.indices {
                            projectionSources.append(.column(idx))
                            rawOutputNames.append(current.columnMetas[idx].name)
                        }
                    }
                case let .column(qualifier, name):
                    let idx = try current.resolveColumnIndex(qualifier: qualifier, name: name)
                    projectionSources.append(.column(idx))
                    rawOutputNames.append(item.alias ?? current.columnMetas[idx].name)
                case let .constant(expr):
                    let eval = try evalConstantExpr(expr)
                    let colType: CSVColumnType
                    switch eval {
                    case let .number(d, _):
                        colType = d.rounded() == d ? .integer : .decimal
                    case .bool:
                        colType = .boolean
                    case .text, .null:
                        colType = .text
                    }
                    projectionSources.append(.constant(value: evalValueToString(eval), type: colType))
                    rawOutputNames.append(item.alias ?? "expr")
                case .aggregate:
                    break
                }
            }

            // Match DuckDB duplicate column naming: name, name_1, name_2
            var seenNameCounts: [String: Int] = [:]
            finalColumnNames = rawOutputNames.map { baseName in
                let count = seenNameCounts[baseName, default: 0]
                seenNameCounts[baseName] = count + 1
                return count == 0 ? baseName : "\(baseName)_\(count)"
            }
            projectedMetas = projectionSources.enumerated().map { offset, source in
                switch source {
                case let .column(idx):
                    let orig = current.columnMetas[idx]
                    return ColumnMeta(tableName: orig.tableName, alias: orig.alias, name: finalColumnNames[offset], type: orig.type)
                case let .constant(_, type):
                    return ColumnMeta(tableName: "__select", alias: nil, name: finalColumnNames[offset], type: type)
                }
            }

            projectedRows = current.rows.map { row in
                TeachingRow(
                    id: row.id,
                    values: projectionSources.map { source in
                        switch source {
                        case let .column(idx): return row.values[idx]
                        case let .constant(value, _): return value
                        }
                    },
                    sourceRowIDs: row.sourceRowIDs
                )
            }
        }

        current = WorkingRelation(columnMetas: projectedMetas, rows: projectedRows)
        relationsByID[selectOutID] = current.snapshot(id: selectOutID, name: "SELECT 投影")
        steps.append(
            TeachingStep(
                id: selectStepID,
                operation: .select,
                sqlRange: ast.selectRange,
                inputRelationIDs: [currentRelationID],
                outputRelationID: selectOutID,
                condition: finalColumnNames.joined(separator: ", "),
                explanation: "投影输出列：\(finalColumnNames.joined(separator: ", "))。",
                simulationStatus: .supported,
                statusReason: nil,
                events: []
            )
        )
        currentRelationID = selectOutID

        // 5b. DISTINCT
        if ast.isDistinct {
            let distinctStepID = nextStepID()
            let distinctOutID = "relation_\(stepCounter)"
            var seenRows: Set<[String?]> = []
            var uniqueRows: [TeachingRow] = []
            var distinctEvents: [TeachingEvent] = []

            for row in current.rows {
                if seenRows.insert(row.values).inserted {
                    uniqueRows.append(row)
                } else {
                    distinctEvents.append(
                        TeachingEvent(
                            id: nextEventID(),
                            type: .rowFiltered,
                            stepID: distinctStepID,
                            leftRowIDs: [row.id],
                            rightRowIDs: [],
                            outputRowID: nil
                        )
                    )
                }
            }

            current = WorkingRelation(columnMetas: current.columnMetas, rows: uniqueRows)
            relationsByID[distinctOutID] = current.snapshot(id: distinctOutID, name: "DISTINCT 去重")
            steps.append(
                TeachingStep(
                    id: distinctStepID,
                    operation: .distinct,
                    sqlRange: ast.selectRange,
                    inputRelationIDs: [currentRelationID],
                    outputRelationID: distinctOutID,
                    condition: "DISTINCT",
                    explanation: "对投影结果去重，保留 \(uniqueRows.count) 行（移除 \(distinctEvents.count) 条重复行）。",
                    simulationStatus: .supported,
                    statusReason: nil,
                    events: distinctEvents
                )
            )
            currentRelationID = distinctOutID
        }

        // 6. ORDER BY
        if let orderBy = ast.orderBy {
            let stepID = nextStepID()
            let outID = "relation_\(stepCounter)"

            let sortedRows: [TeachingRow]
            var hiddenSortKeys: [String] = []
            if isGroupedQuery {
                let resolvedKeys: [(index: Int, ascending: Bool)] = try orderBy.items.map { item in
                    let idx = try current.resolveColumnIndex(qualifier: nil, name: item.name)
                    return (idx, item.ascending)
                }
                sortedRows = current.rows.sorted { lhsRow, rhsRow in
                    for key in resolvedKeys {
                        let meta = current.columnMetas[key.index]
                        let lhsVal = toEvalValue(lhsRow.values[key.index], type: meta.type)
                        let rhsVal = toEvalValue(rhsRow.values[key.index], type: meta.type)
                        let cmp = compareForSort(lhsVal, rhsVal, ascending: key.ascending)
                        if cmp != .orderedSame {
                            return cmp == .orderedAscending
                        }
                    }
                    return false
                }
            } else {
                let resolvedKeys: [(indexInPreSelect: Int, ascending: Bool)] = try orderBy.items.map { item in
                    let idx = try preSelectRelation.resolveColumnIndex(qualifier: item.qualifier, name: item.name)
                    if (try? current.resolveColumnIndex(qualifier: item.qualifier, name: item.name)) == nil {
                        let displayKey = item.qualifier.map { "\($0).\(item.name)" } ?? item.name
                        hiddenSortKeys.append(displayKey)
                    }
                    return (idx, item.ascending)
                }

                let paired = zip(preSelectRelation.rows, current.rows).sorted { lhsPair, rhsPair in
                    for key in resolvedKeys {
                        let meta = preSelectRelation.columnMetas[key.indexInPreSelect]
                        let lhsVal = toEvalValue(lhsPair.0.values[key.indexInPreSelect], type: meta.type)
                        let rhsVal = toEvalValue(rhsPair.0.values[key.indexInPreSelect], type: meta.type)
                        let cmp = compareForSort(lhsVal, rhsVal, ascending: key.ascending)
                        if cmp != .orderedSame {
                            return cmp == .orderedAscending
                        }
                    }
                    return false
                }
                sortedRows = paired.map(\.1)
            }
            let sortEvents = sortedRows.map { row in
                TeachingEvent(
                    id: nextEventID(),
                    type: .rowSorted,
                    stepID: stepID,
                    leftRowIDs: [row.id],
                    rightRowIDs: [],
                    outputRowID: row.id
                )
            }

            let orderExplanation: String
            if hiddenSortKeys.isEmpty {
                orderExplanation = "按 \(orderBy.text) 排序（\(sortedRows.count) 行）。"
            } else {
                let keyList = hiddenSortKeys.joined(separator: ", ")
                orderExplanation = "按 \(orderBy.text) 排序（\(sortedRows.count) 行）。注意：排序键 \(keyList) 未包含在 SELECT 输出列中，SQL 会依据上游表中的原始字段值进行排序。"
            }

            current = WorkingRelation(columnMetas: current.columnMetas, rows: sortedRows)
            relationsByID[outID] = current.snapshot(id: outID, name: "ORDER BY 排序后")
            steps.append(
                TeachingStep(
                    id: stepID,
                    operation: .orderBy,
                    sqlRange: orderBy.range,
                    inputRelationIDs: [currentRelationID],
                    outputRelationID: outID,
                    condition: orderBy.text,
                    explanation: orderExplanation,
                    simulationStatus: .supported,
                    statusReason: nil,
                    events: sortEvents
                )
            )
            currentRelationID = outID
        }

        // 6. LIMIT
        if let limit = ast.limit {
            let stepID = nextStepID()
            let outID = "relation_\(stepCounter)"
            let limitedRows = Array(current.rows.prefix(limit.count))
            let limitEvents = limitedRows.map { row in
                TeachingEvent(
                    id: nextEventID(),
                    type: .rowLimited,
                    stepID: stepID,
                    leftRowIDs: [row.id],
                    rightRowIDs: [],
                    outputRowID: row.id
                )
            }

            current = WorkingRelation(columnMetas: current.columnMetas, rows: limitedRows)
            relationsByID[outID] = current.snapshot(id: outID, name: "LIMIT 截断后")
            steps.append(
                TeachingStep(
                    id: stepID,
                    operation: .limit,
                    sqlRange: limit.range,
                    inputRelationIDs: [currentRelationID],
                    outputRelationID: outID,
                    condition: "LIMIT \(limit.count)",
                    explanation: "截取前 \(limit.count) 行，输出 \(limitedRows.count) 行。",
                    simulationStatus: .supported,
                    statusReason: nil,
                    events: limitEvents
                )
            )
            currentRelationID = outID
        }

        // 7. RESULT
        let resultStepID = nextStepID()
        let resultID = "result"
        relationsByID[resultID] = current.snapshot(id: resultID, name: "最终结果")
        let resultEvents = current.rows.map { row in
            TeachingEvent(
                id: nextEventID(),
                type: .resultEmitted,
                stepID: resultStepID,
                leftRowIDs: row.sourceRowIDs,
                rightRowIDs: [],
                outputRowID: row.id
            )
        }
        steps.append(
            TeachingStep(
                id: resultStepID,
                operation: .result,
                sqlRange: nil,
                inputRelationIDs: [currentRelationID],
                outputRelationID: resultID,
                condition: nil,
                explanation: "生成最终查询结果（\(current.rows.count) 行，\(current.columnNames.count) 列）。",
                simulationStatus: .supported,
                statusReason: nil,
                events: resultEvents
            )
        )

        let simulatedResult = QueryResult(
            columns: current.columnNames,
            rows: current.rows.map(\.values)
        )

        let verificationStatus: TeachingVerificationStatus
        let finalAnalysisStatus: TeachingAnalysisStatus
        if let actualResult {
            verificationStatus = Self.verify(
                simulated: simulatedResult,
                against: actualResult,
                ordered: ast.orderBy != nil
            )
            if case .mismatch = verificationStatus {
                finalAnalysisStatus = .partial
            } else {
                finalAnalysisStatus = .fullySupported
            }
        } else {
            verificationStatus = .notApplicable(reason: "未提供 DuckDB 实际结果进行交叉校验。")
            finalAnalysisStatus = .fullySupported
        }

        let plan = TeachingPlan(
            analysisStatus: finalAnalysisStatus,
            sourceDialect: dialect,
            executionDialect: .auto,
            steps: steps
        )
        return TeachingAnalysisResult(
            plan: plan,
            relationsByID: relationsByID,
            simulatedResult: simulatedResult,
            verificationStatus: verificationStatus
        )
    }

    // MARK: - Expression Evaluation

    func toEvalValue(_ raw: String?, type: CSVColumnType) -> EvalValue {
        guard let raw else { return .null }
        switch type {
        case .integer, .decimal:
            if let num = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return .number(num, raw: raw)
            }
            return .text(raw)
        case .boolean:
            return .bool(raw.lowercased() == "true")
        case .text:
            return .text(raw)
        }
    }

    func evalConstantExpr(_ expr: ExprAST) throws -> EvalValue {
        switch expr {
        case let .number(num, raw): return .number(num, raw: raw)
        case let .string(str): return .text(str)
        case let .bool(flag): return .bool(flag)
        case .null: return .null
        default:
            throw TeachingAnalysisDegradation(status: .partial, reason: "不支持的常量投影表达式。")
        }
    }

    func evalExpr(
        _ expr: ExprAST,
        relation: WorkingRelation,
        row: TeachingRow,
        outerBindings: [(meta: ColumnMeta, value: String?)] = []
    ) throws -> EvalValue {
        switch expr {
        case let .column(qualifier, name):
            if let idx = try? relation.resolveColumnIndex(qualifier: qualifier, name: name) {
                return toEvalValue(row.values[idx], type: relation.columnMetas[idx].type)
            }
            if let outer = resolveOuterBinding(qualifier: qualifier, name: name, in: outerBindings) {
                return toEvalValue(outer.value, type: outer.meta.type)
            }
            // Trigger standard resolution error for diagnostics
            _ = try relation.resolveColumnIndex(qualifier: qualifier, name: name)
            return .null
        case let .number(num, raw):
            return .number(num, raw: raw)
        case let .string(str):
            return .text(str)
        case let .bool(flag):
            return .bool(flag)
        case .null:
            return .null
        default:
            throw TeachingAnalysisDegradation(status: .partial, reason: "不支持的标量表达式。")
        }
    }

    func resolveOuterBinding(
        qualifier: String?,
        name: String,
        in bindings: [(meta: ColumnMeta, value: String?)]
    ) -> (meta: ColumnMeta, value: String?)? {
        let matches = bindings.filter { entry in
            guard entry.meta.name.caseInsensitiveCompare(name) == .orderedSame else { return false }
            if let qualifier {
                return entry.meta.tableName.caseInsensitiveCompare(qualifier) == .orderedSame ||
                    entry.meta.alias?.caseInsensitiveCompare(qualifier) == .orderedSame
            }
            return true
        }
        return matches.count == 1 ? matches[0] : matches.last
    }

    func evalPredicate(
        _ expr: ExprAST,
        relation: WorkingRelation,
        row: TeachingRow,
        tables: [ImportedTable] = [],
        outerBindings: [(meta: ColumnMeta, value: String?)] = []
    ) throws -> TriBool {
        switch expr {
        case let .and(lhs, rhs):
            let l = try evalPredicate(lhs, relation: relation, row: row, tables: tables, outerBindings: outerBindings)
            if l == .false { return .false }
            let r = try evalPredicate(rhs, relation: relation, row: row, tables: tables, outerBindings: outerBindings)
            if r == .false { return .false }
            return (l == .true && r == .true) ? .true : .unknown
        case let .or(lhs, rhs):
            let l = try evalPredicate(lhs, relation: relation, row: row, tables: tables, outerBindings: outerBindings)
            if l == .true { return .true }
            let r = try evalPredicate(rhs, relation: relation, row: row, tables: tables, outerBindings: outerBindings)
            if r == .true { return .true }
            return (l == .false && r == .false) ? .false : .unknown
        case let .not(inner):
            switch try evalPredicate(inner, relation: relation, row: row, tables: tables, outerBindings: outerBindings) {
            case .true: return .false
            case .false: return .true
            case .unknown: return .unknown
            }
        case let .isNull(inner, negated):
            let val = try evalExpr(inner, relation: relation, row: row, outerBindings: outerBindings)
            let isNull: Bool
            if case .null = val { isNull = true } else { isNull = false }
            return (negated ? !isNull : isNull) ? .true : .false
        case let .comparison(lhs, op, rhs):
            let l = try evalExpr(lhs, relation: relation, row: row, outerBindings: outerBindings)
            let r = try evalExpr(rhs, relation: relation, row: row, outerBindings: outerBindings)
            return compareValues(l, op: op, r)
        case let .inList(lhsExpr, values, negated):
            let l = try evalExpr(lhsExpr, relation: relation, row: row, outerBindings: outerBindings)
            let rhsValues = try values.map { try evalExpr($0, relation: relation, row: row, outerBindings: outerBindings) }
            return evaluateInValues(l, against: rhsValues, negated: negated)
        case let .inSubquery(lhsExpr, subquery, negated):
            let l = try evalExpr(lhsExpr, relation: relation, row: row, outerBindings: outerBindings)
            let currentBindings = outerBindings + zip(relation.columnMetas, row.values).map { ($0, $1) }
            let subResult = try simulate(
                ast: subquery,
                dialect: .auto,
                tables: tables,
                actualResult: nil,
                outerBindings: currentBindings
            )
            guard let subSnap = subResult.relationsByID["result"], subSnap.columns.count == 1 else {
                throw TeachingAnalysisDegradation(status: .partial, reason: "IN 子查询必须返回单列结果。")
            }
            let inferredType = inferType(from: subSnap.rows.compactMap { $0.values.first ?? nil })
            let subValues = subSnap.rows.map { toEvalValue($0.values.first ?? nil, type: inferredType) }
            return evaluateInValues(l, against: subValues, negated: negated)
        case let .exists(subquery):
            let currentBindings = outerBindings + zip(relation.columnMetas, row.values).map { ($0, $1) }
            let subResult = try simulate(
                ast: subquery,
                dialect: .auto,
                tables: tables,
                actualResult: nil,
                outerBindings: currentBindings
            )
            guard let subSnap = subResult.relationsByID["result"] else {
                throw TeachingAnalysisDegradation(status: .partial, reason: "EXISTS 子查询模拟失败。")
            }
            return subSnap.rows.isEmpty ? .false : .true
        case .column, .bool:
            let val = try evalExpr(expr, relation: relation, row: row, outerBindings: outerBindings)
            switch val {
            case .null: return .unknown
            case let .bool(b): return b ? .true : .false
            default:
                throw TeachingAnalysisDegradation(status: .partial, reason: "无法将非布尔值直接作为条件。")
            }
        default:
            return .unknown
        }
    }

    func evaluateInValues(_ lhs: EvalValue, against rhsValues: [EvalValue], negated: Bool) -> TriBool {
        if rhsValues.isEmpty {
            return negated ? .true : .false
        }
        if case .null = lhs {
            return .unknown
        }
        var hasNull = false
        for rhs in rhsValues {
            if case .null = rhs {
                hasNull = true
                continue
            }
            if compareValues(lhs, op: "=", rhs) == .true {
                return negated ? .false : .true
            }
        }
        if hasNull {
            return .unknown
        }
        return negated ? .true : .false
    }

    func compareValues(_ lhs: EvalValue, op: String, _ rhs: EvalValue) -> TriBool {
        if case .null = lhs { return .unknown }
        if case .null = rhs { return .unknown }

        let ordering: ComparisonResult
        switch (lhs, rhs) {
        case let (.number(a, _), .number(b, _)):
            if a < b { ordering = .orderedAscending }
            else if a > b { ordering = .orderedDescending }
            else { ordering = .orderedSame }
        case let (.text(a), .text(b)):
            ordering = a.compare(b)
        case let (.bool(a), .bool(b)):
            if a == b { ordering = .orderedSame }
            else { ordering = a ? .orderedDescending : .orderedAscending }
        case let (.number(_, aRaw), .text(b)):
            if let bNum = Double(b), let aNum = Double(aRaw) {
                ordering = aNum < bNum ? .orderedAscending : (aNum > bNum ? .orderedDescending : .orderedSame)
            } else {
                ordering = aRaw.compare(b)
            }
        case let (.text(a), .number(_, bRaw)):
            if let aNum = Double(a), let bNum = Double(bRaw) {
                ordering = aNum < bNum ? .orderedAscending : (aNum > bNum ? .orderedDescending : .orderedSame)
            } else {
                ordering = a.compare(bRaw)
            }
        default:
            return .unknown
        }

        let matched: Bool
        switch op {
        case "=": matched = ordering == .orderedSame
        case "!=", "<>": matched = ordering != .orderedSame
        case "<": matched = ordering == .orderedAscending
        case "<=": matched = ordering != .orderedDescending
        case ">": matched = ordering == .orderedDescending
        case ">=": matched = ordering != .orderedAscending
        default: matched = false
        }
        return matched ? .true : .false
    }

    func compareForSort(_ lhs: EvalValue, _ rhs: EvalValue, ascending: Bool) -> ComparisonResult {
        // DuckDB default: NULLS LAST for both ASC and DESC
        switch (lhs, rhs) {
        case (.null, .null):
            return .orderedSame
        case (.null, _):
            return .orderedDescending
        case (_, .null):
            return .orderedAscending
        default:
            let ascResult: ComparisonResult
            switch (lhs, rhs) {
            case let (.number(a, _), .number(b, _)):
                ascResult = a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
            case let (.text(a), .text(b)):
                ascResult = a.compare(b)
            case let (.bool(a), .bool(b)):
                ascResult = (a == b) ? .orderedSame : (a ? .orderedDescending : .orderedAscending)
            default:
                ascResult = .orderedSame
            }
            if ascResult == .orderedSame { return .orderedSame }
            if ascending { return ascResult }
            return ascResult == .orderedAscending ? .orderedDescending : .orderedAscending
        }
    }

    // MARK: - Group & Aggregate Evaluation

    func evalAggregate(
        funcName: AggregateFuncAST,
        isStar: Bool,
        qualifier: String?,
        columnName: String?,
        relation: WorkingRelation,
        rows: [TeachingRow]
    ) throws -> EvalValue {
        if funcName == .count, isStar {
            return .number(Double(rows.count), raw: String(rows.count))
        }
        guard let columnName else {
            throw TeachingAnalysisDegradation(status: .partial, reason: "聚合函数缺少字段参数。")
        }
        let idx = try relation.resolveColumnIndex(qualifier: qualifier, name: columnName)
        let meta = relation.columnMetas[idx]
        let nonNullValues = rows.compactMap { row -> EvalValue? in
            let val = toEvalValue(row.values[idx], type: meta.type)
            if case .null = val { return nil }
            return val
        }

        switch funcName {
        case .count:
            return .number(Double(nonNullValues.count), raw: String(nonNullValues.count))
        case .sum:
            guard !nonNullValues.isEmpty else { return .null }
            var total = 0.0
            for val in nonNullValues {
                guard case let .number(num, _) = val else {
                    throw TeachingAnalysisDegradation(status: .partial, reason: "SUM 仅支持数值列。")
                }
                total += num
            }
            if meta.type == .integer, total.rounded() == total {
                return .number(total, raw: String(Int64(total)))
            }
            return .number(total, raw: String(total))
        case .avg:
            guard !nonNullValues.isEmpty else { return .null }
            var total = 0.0
            for val in nonNullValues {
                guard case let .number(num, _) = val else {
                    throw TeachingAnalysisDegradation(status: .partial, reason: "AVG 仅支持数值列。")
                }
                total += num
            }
            let avg = total / Double(nonNullValues.count)
            return .number(avg, raw: String(avg))
        case .min:
            guard var best = nonNullValues.first else { return .null }
            for val in nonNullValues.dropFirst() where compareForSort(val, best, ascending: true) == .orderedAscending {
                best = val
            }
            return best
        case .max:
            guard var best = nonNullValues.first else { return .null }
            for val in nonNullValues.dropFirst() where compareForSort(val, best, ascending: true) == .orderedDescending {
                best = val
            }
            return best
        }
    }

    func evalValueToString(_ value: EvalValue) -> String? {
        switch value {
        case .null: return nil
        case let .number(_, raw): return raw
        case let .text(str): return str
        case let .bool(flag): return flag ? "true" : "false"
        }
    }

    func evalGroupExpr(
        _ expr: ExprAST,
        baseRelation: WorkingRelation,
        groupRows: [TeachingRow],
        keyColumns: [Int],
        keyValues: [String?]
    ) throws -> EvalValue {
        switch expr {
        case let .aggregate(funcName, isStar, qualifier, columnName):
            return try evalAggregate(
                funcName: funcName,
                isStar: isStar,
                qualifier: qualifier,
                columnName: columnName,
                relation: baseRelation,
                rows: groupRows
            )
        case let .column(qualifier, name):
            let idx = try baseRelation.resolveColumnIndex(qualifier: qualifier, name: name)
            guard let keyOffset = keyColumns.firstIndex(of: idx) else {
                throw TeachingAnalysisDegradation(status: .partial, reason: "HAVING 中引用的字段 \(name) 必须出现在 GROUP BY 中。")
            }
            return toEvalValue(keyValues[keyOffset], type: baseRelation.columnMetas[idx].type)
        case let .number(num, raw):
            return .number(num, raw: raw)
        case let .string(str):
            return .text(str)
        case let .bool(flag):
            return .bool(flag)
        case .null:
            return .null
        default:
            throw TeachingAnalysisDegradation(status: .partial, reason: "HAVING 包含不支持的表达式。")
        }
    }

    func evalGroupPredicate(
        _ expr: ExprAST,
        baseRelation: WorkingRelation,
        groupRows: [TeachingRow],
        keyColumns: [Int],
        keyValues: [String?]
    ) throws -> TriBool {
        switch expr {
        case let .and(lhs, rhs):
            let l = try evalGroupPredicate(lhs, baseRelation: baseRelation, groupRows: groupRows, keyColumns: keyColumns, keyValues: keyValues)
            if l == .false { return .false }
            let r = try evalGroupPredicate(rhs, baseRelation: baseRelation, groupRows: groupRows, keyColumns: keyColumns, keyValues: keyValues)
            if r == .false { return .false }
            return (l == .true && r == .true) ? .true : .unknown
        case let .or(lhs, rhs):
            let l = try evalGroupPredicate(lhs, baseRelation: baseRelation, groupRows: groupRows, keyColumns: keyColumns, keyValues: keyValues)
            if l == .true { return .true }
            let r = try evalGroupPredicate(rhs, baseRelation: baseRelation, groupRows: groupRows, keyColumns: keyColumns, keyValues: keyValues)
            if r == .true { return .true }
            return (l == .false && r == .false) ? .false : .unknown
        case let .not(inner):
            switch try evalGroupPredicate(inner, baseRelation: baseRelation, groupRows: groupRows, keyColumns: keyColumns, keyValues: keyValues) {
            case .true: return .false
            case .false: return .true
            case .unknown: return .unknown
            }
        case let .isNull(inner, negated):
            let val = try evalGroupExpr(inner, baseRelation: baseRelation, groupRows: groupRows, keyColumns: keyColumns, keyValues: keyValues)
            let isNull: Bool
            if case .null = val { isNull = true } else { isNull = false }
            return (negated ? !isNull : isNull) ? .true : .false
        case let .comparison(lhs, op, rhs):
            let l = try evalGroupExpr(lhs, baseRelation: baseRelation, groupRows: groupRows, keyColumns: keyColumns, keyValues: keyValues)
            let r = try evalGroupExpr(rhs, baseRelation: baseRelation, groupRows: groupRows, keyColumns: keyColumns, keyValues: keyValues)
            return compareValues(l, op: op, r)
        default:
            return .unknown
        }
    }

    // MARK: - Non-recursive CTE Simulation

    func simulateWithCTE(
        withAST: SQLWithQueryAST,
        dialect: SQLDialect,
        tables: [ImportedTable],
        actualResult: QueryResult?
    ) throws -> TeachingAnalysisResult {
        if withAST.isRecursive {
            throw TeachingAnalysisDegradation(
                status: .partial,
                reason: "当前教学模拟器暂不支持递归 CTE（WITH RECURSIVE），仅执行真实查询。"
            )
        }

        var workingTables = tables
        var combinedRelations: [String: TeachingRelationSnapshot] = [:]
        var cteSteps: [TeachingStep] = []

        for (index, cte) in withAST.ctes.enumerated() {
            let cteResult = try simulate(ast: cte.query, dialect: dialect, tables: workingTables, actualResult: nil)
            guard let finalSnap = cteResult.relationsByID["result"] else {
                throw TeachingAnalysisDegradation(status: .partial, reason: "CTE \(cte.name) 模拟失败。")
            }

            // Build ImportedTable from CTE snapshot so subsequent CTEs / main query can query it
            let inferredCols: [CSVColumn] = finalSnap.columns.enumerated().map { colIdx, colName in
                let sampleVals = finalSnap.rows.compactMap { $0.values[colIdx] }
                let colType = inferType(from: sampleVals)
                return CSVColumn(name: colName, inferredType: colType)
            }
            let rawRows: [[String]] = finalSnap.rows.map { row in
                row.values.map { $0 ?? "" }
            }
            let cteTable = ImportedTable(name: cte.name, columns: inferredCols, rows: rawRows)
            workingTables.removeAll { $0.name.caseInsensitiveCompare(cte.name) == .orderedSame }
            workingTables.append(cteTable)

            let cteSnapshotID = "cte:\(cte.name)"
            let cteSnapshot = TeachingRelationSnapshot(
                id: cteSnapshotID,
                name: "CTE: \(cte.name)",
                columns: finalSnap.columns,
                rows: finalSnap.rows
            )
            combinedRelations[cteSnapshotID] = cteSnapshot

            // Collect upstream dependencies referenced in this CTE
            let baseInputID = cteResult.plan.steps.first?.inputRelationIDs.first
            var depIDs: [String] = []
            if let baseInputID, let snap = cteResult.relationsByID[baseInputID] {
                combinedRelations[baseInputID] = snap
                depIDs.append(baseInputID)
            }
            for step in cteResult.plan.steps where step.operation == .innerJoin || step.operation == .leftJoin {
                if let rightID = step.inputRelationIDs.dropFirst().first, let snap = cteResult.relationsByID[rightID] {
                    combinedRelations[rightID] = snap
                    if !depIDs.contains(rightID) { depIDs.append(rightID) }
                }
            }

            let stepID = String(format: "cte_%03d", index + 1)
            let depNames = depIDs.map { combinedRelations[$0]?.name ?? $0 }.joined(separator: ", ")
            cteSteps.append(
                TeachingStep(
                    id: stepID,
                    operation: .cte,
                    sqlRange: cte.range,
                    inputRelationIDs: depIDs,
                    outputRelationID: cteSnapshotID,
                    condition: cte.name,
                    explanation: "构建临时结果集 CTE \(cte.name)（依赖：\(depNames.isEmpty ? "无" : depNames)，产出 \(finalSnap.rows.count) 行）。",
                    simulationStatus: .supported,
                    statusReason: nil,
                    events: []
                )
            )
        }

        let mainResult = try simulate(ast: withAST.mainQuery, dialect: dialect, tables: workingTables, actualResult: actualResult)

        for (key, value) in mainResult.relationsByID {
            combinedRelations[key] = value
        }

        let allSteps = cteSteps + mainResult.plan.steps
        let finalPlan = TeachingPlan(
            analysisStatus: mainResult.plan.analysisStatus,
            sourceDialect: dialect,
            executionDialect: .auto,
            steps: allSteps
        )

        return TeachingAnalysisResult(
            plan: finalPlan,
            relationsByID: combinedRelations,
            simulatedResult: mainResult.simulatedResult,
            verificationStatus: mainResult.verificationStatus
        )
    }

    private func inferType(from values: [String]) -> CSVColumnType {
        guard !values.isEmpty else { return .text }
        if values.allSatisfy({ Int64($0.trimmingCharacters(in: .whitespacesAndNewlines)) != nil }) {
            return .integer
        }
        if values.allSatisfy({ Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) != nil }) {
            return .decimal
        }
        if values.allSatisfy({ ["true", "false"].contains($0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }) {
            return .boolean
        }
        return .text
    }
}
