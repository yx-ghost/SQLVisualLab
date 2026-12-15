import Combine
import Foundation

@MainActor
final class AIAssistantViewModel: ObservableObject {
    @Published var selectedPreset: AIProviderPreset = .openAI
    @Published var wireFormat: AIWireFormat = AIProviderPreset.openAI.defaultWireFormat
    @Published var endpointURLString = AIProviderPreset.openAI.defaultEndpoint
    @Published var modelName = AIProviderPreset.openAI.defaultModel
    @Published var apiKeyInput = ""
    @Published private(set) var hasSavedAPIKey = false

    @Published private(set) var customProfiles: [CustomAIEndpointProfile] = []
    @Published var selectedCustomProfileID: UUID?

    @Published var explainPromptTemplate = AIServiceDefaults.explainSystemPrompt
    @Published var generatePromptTemplate = AIServiceDefaults.generateSystemPrompt
    @Published private(set) var promptSavedNotice: String?

    @Published var questionText = ""
    @Published private(set) var generatedSQL: String?
    @Published private(set) var isGeneratedSQLSafe = false
    @Published private(set) var safetyWarning: String?
    @Published private(set) var explanationText: String?
    @Published private(set) var connectionTestMessage: String?
    @Published private(set) var connectionTestSucceeded = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var isLoading = false

    private let aiService: AIService
    private let keyStore: APIKeyStore
    private let parser: SQLParserService
    private let customProfilesDefaultsKey = "com.sqlvisuallab.ai.customProfiles"
    private let selectedPresetDefaultsKey = "com.sqlvisuallab.ai.selectedPreset"
    private let selectedCustomProfileIDDefaultsKey = "com.sqlvisuallab.ai.selectedCustomProfileID"
    private let explainPromptDefaultsKey = "com.sqlvisuallab.ai.explainPrompt"
    private let generatePromptDefaultsKey = "com.sqlvisuallab.ai.generatePrompt"

    init(
        aiService: AIService = OpenAICompatibleAIService(),
        keyStore: APIKeyStore = KeychainStore(),
        parser: SQLParserService = ConservativeSQLParserService()
    ) {
        self.aiService = aiService
        self.keyStore = keyStore
        self.parser = parser
        if let data = UserDefaults.standard.data(forKey: customProfilesDefaultsKey),
           let decoded = try? JSONDecoder().decode([CustomAIEndpointProfile].self, from: data) {
            self.customProfiles = decoded
        }
        if let rawPreset = UserDefaults.standard.string(forKey: selectedPresetDefaultsKey),
           let savedPreset = AIProviderPreset(rawValue: rawPreset) {
            self.selectedPreset = savedPreset
            if savedPreset == .custom,
               let rawID = UserDefaults.standard.string(forKey: selectedCustomProfileIDDefaultsKey),
               let savedID = UUID(uuidString: rawID),
               let profile = customProfiles.first(where: { $0.id == savedID }) {
                self.selectedCustomProfileID = profile.id
                self.endpointURLString = profile.endpointURL
                self.modelName = profile.model
                self.wireFormat = profile.wireFormat
            } else {
                self.endpointURLString = savedPreset.defaultEndpoint
                self.modelName = savedPreset.defaultModel
                self.wireFormat = savedPreset.defaultWireFormat
            }
        }
        if let savedExplain = UserDefaults.standard.string(forKey: explainPromptDefaultsKey),
           !savedExplain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.explainPromptTemplate = savedExplain
        }
        if let savedGenerate = UserDefaults.standard.string(forKey: generatePromptDefaultsKey),
           !savedGenerate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.generatePromptTemplate = savedGenerate
        }
        self.hasSavedAPIKey = keyStore.loadAPIKey(for: activeKeychainAccount) != nil
    }

    private var activeKeychainAccount: String {
        if selectedPreset == .custom, let id = selectedCustomProfileID,
           let profile = customProfiles.first(where: { $0.id == id }) {
            return profile.keychainAccount
        }
        return selectedPreset.rawValue
    }

    func selectPreset(_ preset: AIProviderPreset) {
        selectedPreset = preset
        if preset != .custom {
            selectedCustomProfileID = nil
            endpointURLString = preset.defaultEndpoint
            modelName = preset.defaultModel
            wireFormat = preset.defaultWireFormat
        } else if let first = customProfiles.first {
            selectCustomProfile(id: first.id)
            return
        } else {
            endpointURLString = preset.defaultEndpoint
            modelName = preset.defaultModel
            wireFormat = preset.defaultWireFormat
        }
        hasSavedAPIKey = keyStore.loadAPIKey(for: activeKeychainAccount) != nil
        persistSelection()
        errorMessage = nil
    }

    func selectCustomProfile(id: UUID) {
        guard let profile = customProfiles.first(where: { $0.id == id }) else { return }
        selectedPreset = .custom
        selectedCustomProfileID = profile.id
        endpointURLString = profile.endpointURL
        modelName = profile.model
        wireFormat = profile.wireFormat
        hasSavedAPIKey = keyStore.loadAPIKey(for: profile.keychainAccount) != nil
        persistSelection()
        errorMessage = nil
    }

    private func persistSelection() {
        UserDefaults.standard.set(selectedPreset.rawValue, forKey: selectedPresetDefaultsKey)
        if let id = selectedCustomProfileID {
            UserDefaults.standard.set(id.uuidString, forKey: selectedCustomProfileIDDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: selectedCustomProfileIDDefaultsKey)
        }
    }

    @discardableResult
    func addCustomProfile(
        name: String,
        endpointURL: String,
        model: String,
        wireFormat: AIWireFormat
    ) -> CustomAIEndpointProfile? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedURL.isEmpty, !trimmedModel.isEmpty else {
            errorMessage = "自定义端点名称、URL 和模型不能为空。"
            return nil
        }
        guard let url = URL(string: trimmedURL), url.scheme?.hasPrefix("http") == true else {
            errorMessage = AIServiceError.invalidEndpoint.errorDescription
            return nil
        }
        let profile = CustomAIEndpointProfile(
            name: trimmedName,
            endpointURL: trimmedURL,
            model: trimmedModel,
            wireFormat: wireFormat
        )
        customProfiles.append(profile)
        persistCustomProfiles()
        selectCustomProfile(id: profile.id)
        return profile
    }

    func deleteCustomProfile(id: UUID) {
        guard let profile = customProfiles.first(where: { $0.id == id }) else { return }
        try? keyStore.deleteAPIKey(for: profile.keychainAccount)
        customProfiles.removeAll { $0.id == id }
        persistCustomProfiles()
        if selectedCustomProfileID == id {
            selectedCustomProfileID = nil
            selectPreset(.custom)
        }
    }

    private func persistCustomProfiles() {
        if let data = try? JSONEncoder().encode(customProfiles) {
            UserDefaults.standard.set(data, forKey: customProfilesDefaultsKey)
        }
    }

    func saveAPIKey() {
        let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "API Key 不能为空。"
            return
        }
        do {
            try keyStore.saveAPIKey(trimmed, for: activeKeychainAccount)
            apiKeyInput = ""
            hasSavedAPIKey = true
            errorMessage = nil
        } catch let error as LocalizedError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = "API Key 保存失败。"
        }
    }

    func deleteAPIKey() {
        do {
            try keyStore.deleteAPIKey(for: activeKeychainAccount)
            hasSavedAPIKey = false
            errorMessage = nil
        } catch let error as LocalizedError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = "API Key 删除失败。"
        }
    }

    func savePromptTemplates() {
        UserDefaults.standard.set(explainPromptTemplate, forKey: explainPromptDefaultsKey)
        UserDefaults.standard.set(generatePromptTemplate, forKey: generatePromptDefaultsKey)
        promptSavedNotice = "提示词已保存。"
    }

    func resetPromptTemplates() {
        explainPromptTemplate = AIServiceDefaults.explainSystemPrompt
        generatePromptTemplate = AIServiceDefaults.generateSystemPrompt
        UserDefaults.standard.removeObject(forKey: explainPromptDefaultsKey)
        UserDefaults.standard.removeObject(forKey: generatePromptDefaultsKey)
        promptSavedNotice = "已恢复默认提示词。"
    }

    func clearExplanation() {
        explanationText = nil
        errorMessage = nil
    }

    func testConnection() async {
        guard let config = buildConfiguration() else { return }
        isLoading = true
        errorMessage = nil
        connectionTestMessage = nil
        connectionTestSucceeded = false
        defer { isLoading = false }

        do {
            let reply = try await aiService.generateSQL(
                question: "Return SELECT 1",
                schema: AISchemaContext(tables: [AISchemaTable(name: "dual", columns: [])], relationships: []),
                dialect: .auto,
                config: config
            )
            connectionTestSucceeded = true
            connectionTestMessage = "连接成功：模型响应 \(reply.prefix(40))"
        } catch let error as LocalizedError {
            connectionTestSucceeded = false
            connectionTestMessage = error.errorDescription
        } catch {
            connectionTestSucceeded = false
            connectionTestMessage = "连接测试失败。"
        }
    }

    func generateSQL(
        tables: [ImportedTable],
        relationships: [TableRelationship],
        dialect: SQLDialect
    ) async {
        let trimmedQuestion = questionText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuestion.isEmpty else {
            errorMessage = AIServiceError.emptyPrompt.errorDescription
            return
        }
        guard !tables.isEmpty else {
            errorMessage = AIServiceError.emptySchema.errorDescription
            return
        }
        guard let config = buildConfiguration() else { return }

        isLoading = true
        errorMessage = nil
        safetyWarning = nil
        defer { isLoading = false }

        do {
            let schema = AISchemaContext.from(tables: tables, relationships: relationships)
            let sql = try await aiService.generateSQL(
                question: trimmedQuestion,
                schema: schema,
                dialect: dialect,
                config: config
            )
            generatedSQL = sql
            let parsed = parser.parse(sql, dialect: dialect)
            if case .supported = parsed.status {
                isGeneratedSQLSafe = true
                safetyWarning = nil
            } else if case let .unsupported(reason) = parsed.status {
                isGeneratedSQLSafe = false
                safetyWarning = "AI 生成的 SQL 未通过只读安全校验：\(reason)"
            }
        } catch let error as LocalizedError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = "生成 SQL 失败。"
        }
    }

    func explainSQL(
        _ sql: String,
        tables: [ImportedTable],
        relationships: [TableRelationship],
        dialect: SQLDialect
    ) async {
        let trimmedSQL = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSQL.isEmpty else {
            errorMessage = "当前编辑器中没有可解释的 SQL。"
            return
        }
        guard !tables.isEmpty else {
            errorMessage = AIServiceError.emptySchema.errorDescription
            return
        }
        guard let config = buildConfiguration() else { return }

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let schema = AISchemaContext.from(tables: tables, relationships: relationships)
            explanationText = try await aiService.explainSQL(
                trimmedSQL,
                schema: schema,
                dialect: dialect,
                config: config
            )
        } catch let error as LocalizedError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = "解释 SQL 失败。"
        }
    }

    private func buildConfiguration() -> AIProviderConfiguration? {
        let apiKey = keyStore.loadAPIKey(for: activeKeychainAccount) ?? keyStore.loadAPIKey()
        guard let apiKey, !apiKey.isEmpty else {
            errorMessage = AIServiceError.missingAPIKey.errorDescription
            return nil
        }
        guard let url = URL(string: endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.hasPrefix("http") == true else {
            errorMessage = AIServiceError.invalidEndpoint.errorDescription
            return nil
        }
        return AIProviderConfiguration(
            endpointURL: url,
            model: modelName.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: apiKey,
            wireFormat: wireFormat,
            generateSystemPrompt: generatePromptTemplate,
            explainSystemPrompt: explainPromptTemplate
        )
    }
}
