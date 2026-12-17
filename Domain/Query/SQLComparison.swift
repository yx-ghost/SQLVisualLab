import Foundation

struct SQLComparisonSideResult: Equatable, Sendable {
    let label: String
    let sql: String
    let queryResult: QueryResult?
    let teachingAnalysis: TeachingAnalysisResult?
    let errorMessage: String?

    var isSuccess: Bool {
        errorMessage == nil && queryResult != nil
    }
}

struct SQLComparisonRowDiff: Equatable, Sendable {
    let columnsEqual: Bool
    let leftRowCount: Int
    let rightRowCount: Int
    let commonRowCount: Int
    let onlyInLeftRows: [[String?]]
    let onlyInRightRows: [[String?]]

    var areResultsIdentical: Bool {
        columnsEqual && onlyInLeftRows.isEmpty && onlyInRightRows.isEmpty && leftRowCount == rightRowCount
    }
}

struct SQLComparisonStepSummary: Equatable, Identifiable, Sendable {
    let id: String
    let stepLabel: String
    let leftDetail: String
    let rightDetail: String
}

struct SQLComparisonReport: Equatable, Sendable {
    let left: SQLComparisonSideResult
    let right: SQLComparisonSideResult
    let rowDiff: SQLComparisonRowDiff?
    let stepSummaries: [SQLComparisonStepSummary]
}

enum SQLComparisonDiffEngine {
    static func buildReport(
        left: SQLComparisonSideResult,
        right: SQLComparisonSideResult
    ) -> SQLComparisonReport {
        let rowDiff: SQLComparisonRowDiff?
        if let lRes = left.queryResult, let rRes = right.queryResult {
            rowDiff = diffRows(left: lRes, right: rRes)
        } else {
            rowDiff = nil
        }

        let stepSummaries = diffSteps(
            leftSteps: left.teachingAnalysis?.plan.steps ?? [],
            leftRelations: left.teachingAnalysis?.relationsByID ?? [:],
            rightSteps: right.teachingAnalysis?.plan.steps ?? [],
            rightRelations: right.teachingAnalysis?.relationsByID ?? [:]
        )

        return SQLComparisonReport(
            left: left,
            right: right,
            rowDiff: rowDiff,
            stepSummaries: stepSummaries
        )
    }

    static func diffRows(left: QueryResult, right: QueryResult) -> SQLComparisonRowDiff {
        let columnsEqual = left.columns == right.columns
        guard columnsEqual else {
            return SQLComparisonRowDiff(
                columnsEqual: false,
                leftRowCount: left.rows.count,
                rightRowCount: right.rows.count,
                commonRowCount: 0,
                onlyInLeftRows: left.rows,
                onlyInRightRows: right.rows
            )
        }

        var rightCounts: [[String?]: Int] = [:]
        for row in right.rows {
            rightCounts[row, default: 0] += 1
        }

        var common = 0
        var onlyLeft: [[String?]] = []
        for row in left.rows {
            if let remaining = rightCounts[row], remaining > 0 {
                rightCounts[row] = remaining - 1
                common += 1
            } else {
                onlyLeft.append(row)
            }
        }

        var leftCounts: [[String?]: Int] = [:]
        for row in left.rows {
            leftCounts[row, default: 0] += 1
        }

        var onlyRight: [[String?]] = []
        for row in right.rows {
            if let remaining = leftCounts[row], remaining > 0 {
                leftCounts[row] = remaining - 1
            } else {
                onlyRight.append(row)
            }
        }

        return SQLComparisonRowDiff(
            columnsEqual: true,
            leftRowCount: left.rows.count,
            rightRowCount: right.rows.count,
            commonRowCount: common,
            onlyInLeftRows: onlyLeft,
            onlyInRightRows: onlyRight
        )
    }

    private static func diffSteps(
        leftSteps: [TeachingStep],
        leftRelations: [String: TeachingRelationSnapshot],
        rightSteps: [TeachingStep],
        rightRelations: [String: TeachingRelationSnapshot]
    ) -> [SQLComparisonStepSummary] {
        let count = max(leftSteps.count, rightSteps.count)
        guard count > 0 else { return [] }

        var summaries: [SQLComparisonStepSummary] = []
        for idx in 0..<count {
            let lStep = idx < leftSteps.count ? leftSteps[idx] : nil
            let rStep = idx < rightSteps.count ? rightSteps[idx] : nil

            let label: String
            if let lOp = lStep?.operation, let rOp = rStep?.operation {
                label = lOp == rOp ? lOp.rawValue : "\(lOp.rawValue) vs \(rOp.rawValue)"
            } else {
                label = lStep?.operation.rawValue ?? rStep?.operation.rawValue ?? "STEP \(idx + 1)"
            }

            let lDesc = formatStepDetail(lStep, relations: leftRelations)
            let rDesc = formatStepDetail(rStep, relations: rightRelations)
            summaries.append(
                SQLComparisonStepSummary(
                    id: "cmp_step_\(idx)",
                    stepLabel: label,
                    leftDetail: lDesc,
                    rightDetail: rDesc
                )
            )
        }
        return summaries
    }

    private static func formatStepDetail(
        _ step: TeachingStep?,
        relations: [String: TeachingRelationSnapshot]
    ) -> String {
        guard let step else { return "（无此步骤）" }
        let outCount = step.outputRelationID.flatMap { relations[$0]?.rows.count }
        let countText = outCount.map { " → \($0) 行" } ?? ""
        return "\(step.operation.rawValue)\(countText)"
    }
}
