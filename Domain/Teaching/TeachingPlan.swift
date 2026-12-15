import Foundation

enum TeachingAnalysisStatus: String, Codable, Sendable {
    case fullySupported = "fully_supported"
    case partial
    case unsupported
}

enum TeachingSimulationStatus: String, Codable, Sendable {
    case supported
    case partial
    case unsupported
}

enum TeachingOperation: String, Codable, Sendable {
    case cte = "CTE"
    case select = "SELECT"
    case distinct = "DISTINCT"
    case from = "FROM"
    case `where` = "WHERE"
    case innerJoin = "INNER_JOIN"
    case leftJoin = "LEFT_JOIN"
    case groupBy = "GROUP_BY"
    case having = "HAVING"
    case orderBy = "ORDER_BY"
    case limit = "LIMIT"
    case result = "RESULT"
}

enum TeachingEventType: String, Codable, Sendable {
    case rowRead = "ROW_READ"
    case rowFiltered = "ROW_FILTERED"
    case joinMatch = "JOIN_MATCH"
    case joinNoMatch = "JOIN_NO_MATCH"
    case nullExtended = "NULL_EXTENDED"
    case groupCreated = "GROUP_CREATED"
    case rowAddedToGroup = "ROW_ADDED_TO_GROUP"
    case aggregateUpdated = "AGGREGATE_UPDATED"
    case groupFiltered = "GROUP_FILTERED"
    case rowSorted = "ROW_SORTED"
    case rowLimited = "ROW_LIMITED"
    case resultEmitted = "RESULT_EMITTED"
}

struct SQLSourceRange: Codable, Equatable, Sendable {
    let start: Int
    let end: Int
}

struct TeachingEvent: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let type: TeachingEventType
    let stepID: String
    let leftRowIDs: [String]
    let rightRowIDs: [String]
    let outputRowID: String?

    enum CodingKeys: String, CodingKey {
        case id = "eventId"
        case type
        case stepID = "stepId"
        case leftRowIDs = "leftRowIds"
        case rightRowIDs = "rightRowIds"
        case outputRowID = "outputRowId"
    }
}

struct TeachingStep: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let operation: TeachingOperation
    let sqlRange: SQLSourceRange?
    let inputRelationIDs: [String]
    let outputRelationID: String?
    let condition: String?
    let explanation: String?
    let simulationStatus: TeachingSimulationStatus
    let statusReason: String?
    let events: [TeachingEvent]

    enum CodingKeys: String, CodingKey {
        case id
        case operation = "operator"
        case sqlRange
        case inputRelationIDs = "inputRelationIds"
        case outputRelationID = "outputRelationId"
        case condition
        case explanation
        case simulationStatus
        case statusReason
        case events
    }
}

struct TeachingPlan: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let analysisStatus: TeachingAnalysisStatus
    let sourceDialect: SQLDialect
    let executionDialect: SQLDialect
    let steps: [TeachingStep]

    init(
        analysisStatus: TeachingAnalysisStatus,
        sourceDialect: SQLDialect,
        executionDialect: SQLDialect = .auto,
        steps: [TeachingStep],
        schemaVersion: Int = TeachingPlan.currentSchemaVersion
    ) {
        self.schemaVersion = schemaVersion
        self.analysisStatus = analysisStatus
        self.sourceDialect = sourceDialect
        self.executionDialect = executionDialect
        self.steps = steps
    }

    func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw TeachingPlanValidationError.invalidSchemaVersion(schemaVersion)
        }

        var stepIDs = Set<String>()
        var eventIDs = Set<String>()
        for step in steps {
            guard !step.id.isEmpty, stepIDs.insert(step.id).inserted else {
                throw TeachingPlanValidationError.duplicateStepID(step.id)
            }
            if let sqlRange = step.sqlRange,
               sqlRange.start < 0 || sqlRange.end < sqlRange.start {
                throw TeachingPlanValidationError.invalidSQLRange(step.id)
            }

            for event in step.events {
                guard !event.id.isEmpty, eventIDs.insert(event.id).inserted else {
                    throw TeachingPlanValidationError.duplicateEventID(event.id)
                }
                guard event.stepID == step.id else {
                    throw TeachingPlanValidationError.eventReferencesUnknownStep(event.id)
                }
            }
        }
    }
}

enum TeachingPlanValidationError: LocalizedError, Equatable {
    case invalidSchemaVersion(Int)
    case duplicateStepID(String)
    case duplicateEventID(String)
    case invalidSQLRange(String)
    case eventReferencesUnknownStep(String)

    var errorDescription: String? {
        switch self {
        case let .invalidSchemaVersion(version):
            return "教学计划版本 \(version) 暂不支持。"
        case let .duplicateStepID(id):
            return "教学步骤 ID 重复：\(id)。"
        case let .duplicateEventID(id):
            return "教学事件 ID 重复：\(id)。"
        case let .invalidSQLRange(stepID):
            return "教学步骤 \(stepID) 的 SQL 范围无效。"
        case let .eventReferencesUnknownStep(eventID):
            return "教学事件 \(eventID) 未正确引用所属步骤。"
        }
    }
}

struct TeachingRow: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let values: [String?]
    let sourceRowIDs: [String]
}

struct TeachingRelationSnapshot: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let columns: [String]
    let rows: [TeachingRow]
}

enum TeachingVerificationStatus: Equatable, Sendable {
    case verifiedConsistent
    case notApplicable(reason: String)
    case mismatch(reason: String)
}

struct TeachingAnalysisResult: Equatable, Sendable {
    let plan: TeachingPlan
    let relationsByID: [String: TeachingRelationSnapshot]
    let simulatedResult: QueryResult?
    let verificationStatus: TeachingVerificationStatus
}
