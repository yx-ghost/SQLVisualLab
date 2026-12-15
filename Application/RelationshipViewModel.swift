import Combine
import Foundation

@MainActor
final class RelationshipViewModel: ObservableObject {
    @Published private(set) var relationships: [TableRelationship] = []
    @Published private(set) var errorMessage: String?

    @discardableResult
    func addRelationship(
        sourceTableName: String,
        sourceColumnName: String,
        targetTableName: String,
        targetColumnName: String,
        type: RelationshipType,
        tables: [ImportedTable]
    ) -> Bool {
        let trimmedSourceTable = sourceTableName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSourceColumn = sourceColumnName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTargetTable = targetTableName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTargetColumn = targetColumnName.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedSourceTable.isEmpty,
              !trimmedSourceColumn.isEmpty,
              !trimmedTargetTable.isEmpty,
              !trimmedTargetColumn.isEmpty else {
            errorMessage = "请选择源表、源字段、目标表和目标字段。"
            return false
        }

        guard let sourceTable = tables.first(where: { $0.name == trimmedSourceTable }),
              let targetTable = tables.first(where: { $0.name == trimmedTargetTable }) else {
            errorMessage = "关系中的数据表必须来自当前已导入的数据源。"
            return false
        }

        guard sourceTable.columns.contains(where: { $0.name == trimmedSourceColumn }),
              targetTable.columns.contains(where: { $0.name == trimmedTargetColumn }) else {
            errorMessage = "关系中的字段必须来自所选数据表。"
            return false
        }

        let isDuplicate = relationships.contains {
            $0.sourceTableName == trimmedSourceTable &&
            $0.sourceColumnName == trimmedSourceColumn &&
            $0.targetTableName == trimmedTargetTable &&
            $0.targetColumnName == trimmedTargetColumn
        }
        guard !isDuplicate else {
            errorMessage = "这条表关系已经存在。"
            return false
        }

        relationships.append(
            TableRelationship(
                sourceTableName: trimmedSourceTable,
                sourceColumnName: trimmedSourceColumn,
                targetTableName: trimmedTargetTable,
                targetColumnName: trimmedTargetColumn,
                type: type
            )
        )
        errorMessage = nil
        return true
    }

    func removeRelationship(_ relationship: TableRelationship) {
        relationships.removeAll { $0.id == relationship.id }
        errorMessage = nil
    }

    func clearError() {
        errorMessage = nil
    }

    func replaceRelationships(_ restoredRelationships: [TableRelationship]) {
        relationships = restoredRelationships
        errorMessage = nil
    }
}

