import Foundation

struct AISchemaColumn: Codable, Equatable, Sendable {
    let name: String
    let type: String
}

struct AISchemaTable: Codable, Equatable, Sendable {
    let name: String
    let columns: [AISchemaColumn]
}

/// Strictly contains schema metadata and user-confirmed relationships—never raw data rows.
struct AISchemaContext: Codable, Equatable, Sendable {
    let tables: [AISchemaTable]
    let relationships: [TableRelationship]

    static func from(tables: [ImportedTable], relationships: [TableRelationship]) -> AISchemaContext {
        let schemaTables = tables.map { table in
            AISchemaTable(
                name: table.name,
                columns: table.columns.map {
                    AISchemaColumn(name: $0.name, type: $0.inferredType.rawValue)
                }
            )
        }
        return AISchemaContext(tables: schemaTables, relationships: relationships)
    }

    func formattedPromptDescription() -> String {
        var lines: [String] = ["Tables:"]
        for table in tables {
            let cols = table.columns.map { "\($0.name) (\($0.type))" }.joined(separator: ", ")
            lines.append("- \(table.name): \(cols)")
        }
        if !relationships.isEmpty {
            lines.append("Relationships:")
            for rel in relationships {
                lines.append("- \(rel.sourceTableName).\(rel.sourceColumnName) -> \(rel.targetTableName).\(rel.targetColumnName) (\(rel.type.rawValue))")
            }
        }
        return lines.joined(separator: "\n")
    }
}

enum AIWireFormat: String, CaseIterable, Codable, Sendable {
    case openAIResponses = "openai_responses"
    case chatCompletions = "chat_completions"
    case anthropicMessages = "anthropic_messages"

    var displayName: String {
        switch self {
        case .openAIResponses: return "OpenAI Responses (/v1/responses)"
        case .chatCompletions: return "Chat Completions (/chat/completions)"
        case .anthropicMessages: return "Anthropic Messages (/v1/messages)"
        }
    }
}

enum AIProviderPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case openAI
    case deepSeek
    case anthropic
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAI: return "OpenAI (Responses API)"
        case .deepSeek: return "DeepSeek"
        case .anthropic: return "Anthropic (Claude)"
        case .custom: return "自定义 (OpenAI 兼容)"
        }
    }

    var defaultEndpoint: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1/responses"
        case .deepSeek: return "https://api.deepseek.com/chat/completions"
        case .anthropic: return "https://api.anthropic.com/v1/messages"
        case .custom: return "http://localhost:11434/v1/chat/completions"
        }
    }

    var defaultModel: String {
        switch self {
        case .openAI: return "gpt-4.1-mini"
        case .deepSeek: return "deepseek-chat"
        case .anthropic: return "claude-sonnet-4-20250514"
        case .custom: return "qwen2.5-coder"
        }
    }

    var defaultWireFormat: AIWireFormat {
        switch self {
        case .openAI: return .openAIResponses
        case .deepSeek, .custom: return .chatCompletions
        case .anthropic: return .anthropicMessages
        }
    }
}

struct CustomAIEndpointProfile: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var endpointURL: String
    var model: String
    var wireFormat: AIWireFormat

    init(
        id: UUID = UUID(),
        name: String,
        endpointURL: String,
        model: String,
        wireFormat: AIWireFormat
    ) {
        self.id = id
        self.name = name
        self.endpointURL = endpointURL
        self.model = model
        self.wireFormat = wireFormat
    }

    var keychainAccount: String {
        "custom_\(id.uuidString)"
    }
}

enum AIServiceDefaults {
    static let generateSystemPrompt = """
    You are an expert SQL assistant. Generate a single read-only SELECT or WITH query in {{dialect}} SQL based ONLY on the provided schema. Do not include markdown fences or explanations—return only the SQL statement.
    """

    static let explainSystemPrompt = """
    You are a SQL teaching assistant. Explain the user's SQL query clearly in Chinese, step by step, based on the schema below. Do not invent query results.
    """
}

struct AIProviderConfiguration: Equatable, Sendable {
    let endpointURL: URL
    let model: String
    let apiKey: String
    let wireFormat: AIWireFormat
    let generateSystemPrompt: String
    let explainSystemPrompt: String

    init(
        endpointURL: URL,
        model: String,
        apiKey: String,
        wireFormat: AIWireFormat = .openAIResponses,
        generateSystemPrompt: String = AIServiceDefaults.generateSystemPrompt,
        explainSystemPrompt: String = AIServiceDefaults.explainSystemPrompt
    ) {
        self.endpointURL = endpointURL
        self.model = model
        self.apiKey = apiKey
        self.wireFormat = wireFormat
        self.generateSystemPrompt = generateSystemPrompt
        self.explainSystemPrompt = explainSystemPrompt
    }
}

enum AIServiceError: LocalizedError, Equatable {
    case missingAPIKey
    case invalidEndpoint
    case emptyPrompt
    case emptySchema
    case networkFailed(String)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "请先配置并保存 API Key（将安全存储在 macOS Keychain 中）。"
        case .invalidEndpoint:
            return "API Endpoint URL 无效。"
        case .emptyPrompt:
            return "请输入自然语言查询需求。"
        case .emptySchema:
            return "请先导入数据表或加载示例数据。"
        case let .networkFailed(message):
            return "AI 请求失败：\(message)"
        case let .invalidResponse(message):
            return "AI 响应解析失败：\(message)"
        }
    }
}

protocol AIService: Sendable {
    func generateSQL(
        question: String,
        schema: AISchemaContext,
        dialect: SQLDialect,
        config: AIProviderConfiguration
    ) async throws -> String

    func explainSQL(
        _ sql: String,
        schema: AISchemaContext,
        dialect: SQLDialect,
        config: AIProviderConfiguration
    ) async throws -> String
}
