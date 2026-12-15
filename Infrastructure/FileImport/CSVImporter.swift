import Foundation

struct CSVImportLimits: Sendable {
    var maxFileBytes: Int = 32 * 1024 * 1024
    var maxRows: Int = 10_000
    var maxColumns: Int = 256
}

enum CSVImportError: LocalizedError, Equatable {
    case unsupportedFileType
    case fileTooLarge(limitBytes: Int)
    case unreadableFile
    case invalidUTF8
    case emptyFile
    case invalidHeader
    case tooManyColumns(limit: Int)
    case tooManyRows(limit: Int)
    case inconsistentColumnCount(row: Int, expected: Int, actual: Int)
    case malformedQuotes

    var errorDescription: String? {
        switch self {
        case .unsupportedFileType:
            return "请选择 CSV 文件。"
        case let .fileTooLarge(limitBytes):
            return "CSV 文件超过大小限制（\(limitBytes / 1024 / 1024) MB）。"
        case .unreadableFile:
            return "无法读取 CSV 文件。"
        case .invalidUTF8:
            return "CSV 文件必须使用 UTF-8 编码。"
        case .emptyFile:
            return "CSV 文件为空。"
        case .invalidHeader:
            return "CSV 表头不能为空，且列名不能重复。"
        case let .tooManyColumns(limit):
            return "CSV 列数超过限制（\(limit) 列）。"
        case let .tooManyRows(limit):
            return "CSV 数据行数超过限制（\(limit) 行）。"
        case let .inconsistentColumnCount(row, expected, actual):
            return "第 \(row) 行列数不一致，应为 \(expected) 列，实际为 \(actual) 列。"
        case .malformedQuotes:
            return "CSV 引号格式不完整。"
        }
    }
}

struct CSVImporter: Sendable {
    let limits: CSVImportLimits

    init(limits: CSVImportLimits = CSVImportLimits()) {
        self.limits = limits
    }

    func importTable(from url: URL) throws -> ImportedTable {
        guard url.pathExtension.lowercased() == "csv" else {
            throw CSVImportError.unsupportedFileType
        }

        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        if let fileSize = values.fileSize, fileSize > limits.maxFileBytes {
            throw CSVImportError.fileTooLarge(limitBytes: limits.maxFileBytes)
        }

        let data: Data
        do {
            data = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw CSVImportError.unreadableFile
        }

        var text = String(data: data, encoding: .utf8)
        if text == nil, data.starts(with: [0xEF, 0xBB, 0xBF]) {
            text = String(data: data.dropFirst(3), encoding: .utf8)
        }
        guard var text else { throw CSVImportError.invalidUTF8 }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CSVImportError.emptyFile
        }

        // Normalize Windows and legacy Mac line endings before iterating by Character.
        // Swift treats CRLF as one grapheme cluster, so parsing it directly would
        // otherwise miss row boundaries.
        text = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let delimiter = detectDelimiter(in: text)
        let records = try parse(text, delimiter: delimiter)
        guard let header = records.first, !header.isEmpty else {
            throw CSVImportError.emptyFile
        }
        guard header.count <= limits.maxColumns else {
            throw CSVImportError.tooManyColumns(limit: limits.maxColumns)
        }
        try validateHeader(header)

        let dataRows = Array(records.dropFirst())
        guard dataRows.count <= limits.maxRows else {
            throw CSVImportError.tooManyRows(limit: limits.maxRows)
        }
        for (offset, row) in dataRows.enumerated() {
            guard row.count == header.count else {
                throw CSVImportError.inconsistentColumnCount(
                    row: offset + 2,
                    expected: header.count,
                    actual: row.count
                )
            }
        }

        let columns = header.enumerated().map { index, name in
            CSVColumn(name: name, inferredType: inferType(values: dataRows.map { $0[index] }))
        }
        let tableName = url.deletingPathExtension().lastPathComponent
        return ImportedTable(name: tableName.isEmpty ? "ImportedTable" : tableName,
                             columns: columns,
                             rows: dataRows)
    }

    private func validateHeader(_ header: [String]) throws {
        var names = Set<String>()
        for name in header {
            let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else { throw CSVImportError.invalidHeader }
            let key = normalized.lowercased()
            guard names.insert(key).inserted else { throw CSVImportError.invalidHeader }
        }
    }

    private func detectDelimiter(in text: String) -> Character {
        let firstLine = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).first.map(String.init) ?? text
        let candidates: [Character] = [",", "\t", ";"]
        return candidates.max(by: { count($0, in: firstLine) < count($1, in: firstLine) }) ?? ","
    }

    private func count(_ delimiter: Character, in line: String) -> Int {
        var quoted = false
        var total = 0
        for character in line {
            if character == "\"" { quoted.toggle() }
            else if character == delimiter && !quoted { total += 1 }
        }
        return total
    }

    private func parse(_ text: String, delimiter: Character) throws -> [[String]] {
        var records: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        let characters = Array(text)
        var index = 0

        while index < characters.count {
            let character = characters[index]
            if quoted {
                if character == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        field.append("\"")
                        index += 2
                    } else {
                        quoted = false
                        index += 1
                    }
                } else {
                    field.append(character)
                    index += 1
                }
            } else if character == "\"" && field.isEmpty {
                quoted = true
                index += 1
            } else if character == delimiter {
                row.append(field)
                field = ""
                index += 1
            } else if character == "\n" || character == "\r" {
                row.append(field)
                field = ""
                if !(row.count == 1 && row[0].isEmpty) { records.append(row) }
                row = []
                if character == "\r", index + 1 < characters.count, characters[index + 1] == "\n" {
                    index += 2
                } else {
                    index += 1
                }
            } else {
                field.append(character)
                index += 1
            }
        }

        guard !quoted else { throw CSVImportError.malformedQuotes }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            records.append(row)
        }
        return records
    }

    private func inferType(values: [String]) -> CSVColumnType {
        let nonEmpty = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return .text }
        if nonEmpty.allSatisfy({ Int($0) != nil }) { return .integer }
        if nonEmpty.allSatisfy({ Double($0) != nil }) { return .decimal }
        if nonEmpty.allSatisfy({ ["true", "false"].contains($0.lowercased()) }) { return .boolean }
        return .text
    }
}
