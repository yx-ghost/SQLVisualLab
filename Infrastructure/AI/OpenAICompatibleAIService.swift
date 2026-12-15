import Foundation

struct OpenAICompatibleAIService: AIService {
    func generateSQL(
        question: String,
        schema: AISchemaContext,
        dialect: SQLDialect,
        config: AIProviderConfiguration
    ) async throws -> String {
        let dialectName = dialect == .auto ? "MySQL/PostgreSQL compatible" : dialect.rawValue
        let basePrompt = config.generateSystemPrompt
            .replacingOccurrences(of: "{{dialect}}", with: dialectName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let systemPrompt = """
        \(basePrompt.isEmpty ? AIServiceDefaults.generateSystemPrompt.replacingOccurrences(of: "{{dialect}}", with: dialectName) : basePrompt)

        \(schema.formattedPromptDescription())
        """
        let raw = try await sendRequest(system: systemPrompt, user: question, config: config)
        return stripMarkdownCodeFence(raw)
    }

    func explainSQL(
        _ sql: String,
        schema: AISchemaContext,
        dialect: SQLDialect,
        config: AIProviderConfiguration
    ) async throws -> String {
        let basePrompt = config.explainSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let systemPrompt = """
        \(basePrompt.isEmpty ? AIServiceDefaults.explainSystemPrompt : basePrompt)

        \(schema.formattedPromptDescription())
        """
        return try await sendRequest(system: systemPrompt, user: "请解释这条 SQL：\n\(sql)", config: config)
    }

    static func buildURLRequest(
        system: String,
        user: String,
        config: AIProviderConfiguration
    ) throws -> URLRequest {
        var request = URLRequest(url: config.endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any]
        switch config.wireFormat {
        case .openAIResponses:
            request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
            payload = [
                "model": config.model,
                "instructions": system,
                "input": user
            ]
        case .chatCompletions:
            request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
            payload = [
                "model": config.model,
                "messages": [
                    ["role": "system", "content": system],
                    ["role": "user", "content": user]
                ],
                "temperature": 0.1
            ]
        case .anthropicMessages:
            request.setValue(config.apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            payload = [
                "model": config.model,
                "max_tokens": 1024,
                "system": system,
                "messages": [
                    ["role": "user", "content": user]
                ]
            ]
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return request
    }

    static func extractText(from data: Data, wireFormat: AIWireFormat) throws -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let preview = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(120) ?? ""
            if preview.lowercased().hasPrefix("<!doctype") || preview.lowercased().hasPrefix("<html") {
                throw AIServiceError.invalidResponse("服务器返回了 HTML 页面而非 JSON，请检查 Endpoint URL 是否包含完整路径（如 /v1/responses 或 /openai/v1/responses）。")
            }
            throw AIServiceError.invalidResponse("响应不是合法 JSON：\(preview)")
        }

        switch wireFormat {
        case .openAIResponses:
            if let outputText = json["output_text"] as? String, !outputText.isEmpty {
                return outputText.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let outputs = json["output"] as? [[String: Any]] {
                for item in outputs {
                    if let itemType = item["type"] as? String, itemType == "reasoning" {
                        continue
                    }
                    if let contents = item["content"] as? [[String: Any]] {
                        let texts = contents.compactMap { content -> String? in
                            if let contentType = content["type"] as? String,
                               contentType != "output_text",
                               contentType != "text" {
                                return nil
                            }
                            return content["text"] as? String
                        }
                        if !texts.isEmpty {
                            return texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                }
            }
            throw AIServiceError.invalidResponse("未在 OpenAI Responses 响应中找到 output_text。")

        case .chatCompletions:
            guard let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let message = first["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                throw AIServiceError.invalidResponse("未在 Chat Completions 响应中找到 message.content。")
            }
            return content.trimmingCharacters(in: .whitespacesAndNewlines)

        case .anthropicMessages:
            guard let contents = json["content"] as? [[String: Any]] else {
                throw AIServiceError.invalidResponse("未在 Anthropic 响应中找到 content。")
            }
            let texts = contents.compactMap { $0["text"] as? String }
            guard !texts.isEmpty else {
                throw AIServiceError.invalidResponse("Anthropic 响应内容为空。")
            }
            return texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func sendRequest(
        system: String,
        user: String,
        config: AIProviderConfiguration
    ) async throws -> String {
        let request = try Self.buildURLRequest(system: system, user: user, config: config)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw AIServiceError.networkFailed(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw AIServiceError.invalidResponse("HTTP \(http.statusCode)：\(body.prefix(200))")
        }

        return try Self.extractText(from: data, wireFormat: config.wireFormat)
    }

    private func stripMarkdownCodeFence(_ text: String) -> String {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            let lines = trimmed.components(separatedBy: .newlines)
            let filtered = lines.dropFirst().drop { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "```" }
            if let last = filtered.last, last.trimmingCharacters(in: .whitespacesAndNewlines) == "```" {
                trimmed = filtered.dropLast().joined(separator: "\n")
            } else {
                trimmed = filtered.joined(separator: "\n")
            }
        }
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
