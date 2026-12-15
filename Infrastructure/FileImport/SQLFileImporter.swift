import Foundation

enum SQLFileImportError: LocalizedError, Equatable {
    case unsupportedExtension
    case fileTooLarge(limit: Int)
    case invalidUTF8
    case readFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedExtension:
            return "请选择 .sql 文件。"
        case let .fileTooLarge(limit):
            return "SQL 文件超过大小限制（最多 \(limit / 1_024 / 1_024) MB）。"
        case .invalidUTF8:
            return "SQL 文件不是有效的 UTF-8 编码。"
        case .readFailed:
            return "SQL 文件读取失败。"
        }
    }
}

struct SQLFileImporter: Sendable {
    let maxFileSize = 5 * 1_024 * 1_024

    func readSQL(from url: URL) throws -> String {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess { url.stopAccessingSecurityScopedResource() }
        }

        guard url.pathExtension.lowercased() == "sql" else {
            throw SQLFileImportError.unsupportedExtension
        }

        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            if let fileSize = attributes[.size] as? NSNumber,
               fileSize.intValue > maxFileSize {
                throw SQLFileImportError.fileTooLarge(limit: maxFileSize)
            }

            let data = try Data(contentsOf: url)
            guard let sql = String(data: data, encoding: .utf8) else {
                throw SQLFileImportError.invalidUTF8
            }
            return sql
        } catch let error as SQLFileImportError {
            throw error
        } catch {
            throw SQLFileImportError.readFailed
        }
    }
}
