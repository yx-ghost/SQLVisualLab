import Foundation

struct ProjectIdentity: Equatable, Sendable {
    let name: String
}

struct ProjectDocument: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let tables: [ImportedTable]
    let relationships: [TableRelationship]
    let selectedTableName: String?

    init(
        tables: [ImportedTable],
        relationships: [TableRelationship],
        selectedTableName: String?,
        schemaVersion: Int = ProjectDocument.currentSchemaVersion
    ) {
        self.schemaVersion = schemaVersion
        self.tables = tables
        self.relationships = relationships
        self.selectedTableName = selectedTableName
    }
}
