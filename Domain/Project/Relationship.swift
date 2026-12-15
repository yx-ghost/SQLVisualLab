import Foundation

enum RelationshipType: String, CaseIterable, Codable, Sendable {
    case oneToOne = "1:1"
    case oneToMany = "1:N"
    case manyToMany = "N:M"

    var displayName: String {
        rawValue
    }
}

struct TableRelationship: Equatable, Identifiable, Codable, Sendable {
    let id: UUID
    let sourceTableName: String
    let sourceColumnName: String
    let targetTableName: String
    let targetColumnName: String
    let type: RelationshipType

    init(
        id: UUID = UUID(),
        sourceTableName: String,
        sourceColumnName: String,
        targetTableName: String,
        targetColumnName: String,
        type: RelationshipType
    ) {
        self.id = id
        self.sourceTableName = sourceTableName
        self.sourceColumnName = sourceColumnName
        self.targetTableName = targetTableName
        self.targetColumnName = targetColumnName
        self.type = type
    }
}

