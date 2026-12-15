import Foundation

enum ProjectRepositoryError: LocalizedError, Equatable {
    case invalidSchemaVersion(Int)
    case invalidDocument(String)
    case readFailed
    case writeFailed
    case encodingFailed
    case decodingFailed

    var errorDescription: String? {
        switch self {
        case let .invalidSchemaVersion(version):
            return "项目文件版本 \(version) 暂不支持。"
        case let .invalidDocument(reason):
            return "项目文件内容无效：\(reason)"
        case .readFailed:
            return "项目文件读取失败。"
        case .writeFailed:
            return "项目文件保存失败。"
        case .encodingFailed:
            return "项目数据编码失败。"
        case .decodingFailed:
            return "项目文件格式无法识别。"
        }
    }
}

struct ProjectRepository: Sendable {
    func encode(_ document: ProjectDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            return try encoder.encode(document)
        } catch {
            throw ProjectRepositoryError.encodingFailed
        }
    }

    func decode(_ data: Data) throws -> ProjectDocument {
        let decoder = JSONDecoder()
        let document: ProjectDocument
        do {
            document = try decoder.decode(ProjectDocument.self, from: data)
        } catch {
            throw ProjectRepositoryError.decodingFailed
        }

        guard document.schemaVersion == ProjectDocument.currentSchemaVersion else {
            throw ProjectRepositoryError.invalidSchemaVersion(document.schemaVersion)
        }
        try validate(document)
        return document
    }

    func save(_ document: ProjectDocument, to url: URL) throws {
        let data = try encode(document)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw ProjectRepositoryError.writeFailed
        }
    }

    func load(from url: URL) throws -> ProjectDocument {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
        }

        do {
            return try decode(Data(contentsOf: url))
        } catch let error as ProjectRepositoryError {
            throw error
        } catch {
            throw ProjectRepositoryError.readFailed
        }
    }

    private func validate(_ document: ProjectDocument) throws {
        var tableNames = Set<String>()
        for table in document.tables {
            guard !table.name.isEmpty, tableNames.insert(table.name).inserted else {
                throw ProjectRepositoryError.invalidDocument("数据表名称必须唯一且不能为空。")
            }

            var columnNames = Set<String>()
            for column in table.columns {
                guard !column.name.isEmpty, columnNames.insert(column.name).inserted else {
                    throw ProjectRepositoryError.invalidDocument("字段名称必须唯一且不能为空。")
                }
            }

            guard table.rows.allSatisfy({ $0.count == table.columns.count }) else {
                throw ProjectRepositoryError.invalidDocument("数据行的字段数量与表结构不一致。")
            }
        }

        if let selectedTableName = document.selectedTableName,
           !tableNames.contains(selectedTableName) {
            throw ProjectRepositoryError.invalidDocument("当前选中的数据表不存在。")
        }

        var relationshipIDs = Set<UUID>()
        for relationship in document.relationships {
            guard relationshipIDs.insert(relationship.id).inserted else {
                throw ProjectRepositoryError.invalidDocument("表关系标识必须唯一。")
            }
            guard let sourceTable = document.tables.first(where: {
                $0.name == relationship.sourceTableName
            }), let targetTable = document.tables.first(where: {
                $0.name == relationship.targetTableName
            }) else {
                throw ProjectRepositoryError.invalidDocument("表关系引用了不存在的数据表。")
            }
            guard sourceTable.columns.contains(where: {
                $0.name == relationship.sourceColumnName
            }), targetTable.columns.contains(where: {
                $0.name == relationship.targetColumnName
            }) else {
                throw ProjectRepositoryError.invalidDocument("表关系引用了不存在的字段。")
            }
        }
    }
}
