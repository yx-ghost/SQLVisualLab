import Combine
import Foundation

@MainActor
final class CSVImportViewModel: ObservableObject {
    @Published private(set) var tables: [ImportedTable] = []
    @Published private(set) var selectedTableName: String?
    @Published private(set) var errorMessage: String?

    private let importer = CSVImporter()
    private let ddlImporter = DDLImporter()

    var selectedTable: ImportedTable? {
        guard let selectedTableName else { return nil }
        return tables.first { $0.name == selectedTableName }
    }

    @discardableResult
    func importCSV(from url: URL) -> ImportedTable? {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
        }

        do {
            let importedTable = try importer.importTable(from: url)
            if let index = tables.firstIndex(where: { $0.name == importedTable.name }) {
                tables[index] = importedTable
            } else {
                tables.append(importedTable)
            }
            selectedTableName = importedTable.name
            errorMessage = nil
            return importedTable
        } catch let error as LocalizedError {
            errorMessage = error.errorDescription ?? "CSV 导入失败。"
        } catch {
            errorMessage = "CSV 导入失败。"
        }
        return nil
    }

    @discardableResult
    func importDDL(_ ddlSQL: String, relationshipViewModel: RelationshipViewModel? = nil) -> [ImportedTable] {
        do {
            let result = try ddlImporter.parse(ddlSQL)
            for table in result.tables {
                if let index = tables.firstIndex(where: { $0.name == table.name }) {
                    tables[index] = table
                } else {
                    tables.append(table)
                }
            }
            if let first = result.tables.first {
                selectedTableName = first.name
            }
            if let relationshipViewModel {
                for rel in result.suggestedRelationships {
                    _ = relationshipViewModel.addRelationship(
                        sourceTableName: rel.sourceTableName,
                        sourceColumnName: rel.sourceColumnName,
                        targetTableName: rel.targetTableName,
                        targetColumnName: rel.targetColumnName,
                        type: rel.type,
                        tables: tables
                    )
                }
            }
            errorMessage = nil
            return result.tables
        } catch let error as LocalizedError {
            errorMessage = error.errorDescription ?? "DDL 导入失败。"
        } catch {
            errorMessage = "DDL 导入失败。"
        }
        return []
    }

    func selectTable(named name: String) {
        guard tables.contains(where: { $0.name == name }) else { return }
        selectedTableName = name
        errorMessage = nil
    }

    func replaceTables(_ restoredTables: [ImportedTable], selectedTableName: String?) {
        tables = restoredTables
        if let selectedTableName,
           restoredTables.contains(where: { $0.name == selectedTableName }) {
            self.selectedTableName = selectedTableName
        } else {
            self.selectedTableName = restoredTables.first?.name
        }
        errorMessage = nil
    }

    @discardableResult
    func updateColumnType(
        tableName: String,
        columnName: String,
        type: CSVColumnType
    ) -> ImportedTable? {
        guard let tableIndex = tables.firstIndex(where: { $0.name == tableName }),
              let columnIndex = tables[tableIndex].columns.firstIndex(where: { $0.name == columnName }) else {
            errorMessage = "找不到要修改的表或字段。"
            return nil
        }

        let table = tables[tableIndex]
        guard table.rows.allSatisfy({ row in
            guard row.indices.contains(columnIndex) else { return false }
            return isValidValue(row[columnIndex], for: type)
        }) else {
            errorMessage = "字段中存在无法转换为\(type.rawValue)的值，请先检查数据。"
            return nil
        }

        guard table.columns[columnIndex].inferredType != type else {
            errorMessage = nil
            return table
        }

        var columns = table.columns
        columns[columnIndex] = CSVColumn(name: columnName, inferredType: type)
        let updatedTable = ImportedTable(name: table.name, columns: columns, rows: table.rows)
        tables[tableIndex] = updatedTable
        errorMessage = nil
        return updatedTable
    }

    private func isValidValue(_ value: String, for type: CSVColumnType) -> Bool {
        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedValue.isEmpty else { return true }

        switch type {
        case .text:
            return true
        case .integer:
            return Int64(trimmedValue) != nil
        case .decimal:
            return Double(trimmedValue) != nil
        case .boolean:
            return ["true", "false"].contains(trimmedValue.lowercased())
        }
    }
}
