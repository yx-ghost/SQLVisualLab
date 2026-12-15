import Foundation

enum CSVColumnType: String, CaseIterable, Codable, Sendable {
    case text
    case integer
    case decimal
    case boolean
}

struct CSVColumn: Codable, Equatable, Sendable {
    let name: String
    let inferredType: CSVColumnType
}

struct ImportedTable: Codable, Equatable, Sendable {
    let name: String
    let columns: [CSVColumn]
    let rows: [[String]]
}
