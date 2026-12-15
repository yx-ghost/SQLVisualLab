import SwiftUI

struct AISettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var aiViewModel: AIAssistantViewModel

    @State private var newProfileName = ""
    @State private var newProfileURL = "http://localhost:11434/v1/chat/completions"
    @State private var newProfileModel = "qwen2.5-coder"
    @State private var newProfileWireFormat: AIWireFormat = .chatCompletions
    @State private var isPromptExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("AI 模型与 Key 配置")
                        .font(.headline)
                    Text("配置模型提供商、自定义端点与 API Key，供「自然语言生成」与「解释 SQL」复用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }

            StatusBanner(
                title: "本地隐私保护",
                message: "仅发送表名、字段名/类型与逻辑关系，绝不发送任何原始数据行；API Key 仅保存在 macOS Keychain 中。",
                systemImage: "lock.shield.fill",
                tint: .blue
            )

            if let errorMessage = aiViewModel.errorMessage {
                StatusBanner(
                    title: "配置提示",
                    message: errorMessage,
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .red
                )
            }

            if let testMsg = aiViewModel.connectionTestMessage {
                StatusBanner(
                    title: aiViewModel.connectionTestSucceeded ? "连接测试通过" : "连接测试失败",
                    message: testMsg,
                    systemImage: aiViewModel.connectionTestSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                    tint: aiViewModel.connectionTestSucceeded ? .green : .red
                )
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Picker("提供商", selection: Binding(
                        get: { aiViewModel.selectedPreset },
                        set: { aiViewModel.selectPreset($0) }
                    )) {
                        ForEach(AIProviderPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .frame(width: 240)

                    Picker("协议格式", selection: $aiViewModel.wireFormat) {
                        ForEach(AIWireFormat.allCases, id: \.self) { format in
                            Text(format.displayName).tag(format)
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField("API Endpoint", text: $aiViewModel.endpointURLString)
                        .textFieldStyle(.roundedBorder)
                    TextField("模型名称", text: $aiViewModel.modelName)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)
                }

                HStack(spacing: 8) {
                    SecureField(
                        aiViewModel.hasSavedAPIKey ? "已保存在 Keychain（输入新 Key 可覆盖）" : "输入当前端点对应的 API Key",
                        text: $aiViewModel.apiKeyInput
                    )
                    .textFieldStyle(.roundedBorder)

                    Button("保存 Key") {
                        aiViewModel.saveAPIKey()
                    }
                    .buttonStyle(.bordered)
                    .disabled(aiViewModel.apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if aiViewModel.hasSavedAPIKey {
                        Button("测试连接") {
                            Task { await aiViewModel.testConnection() }
                        }
                        .buttonStyle(.bordered)
                        .disabled(aiViewModel.isLoading)

                        Button("清除", role: .destructive) {
                            aiViewModel.deleteAPIKey()
                        }
                        .buttonStyle(.bordered)
                    }

                    StatusChip(
                        title: aiViewModel.hasSavedAPIKey ? "已配置 Key" : "未配置 Key",
                        systemImage: aiViewModel.hasSavedAPIKey ? "key.fill" : "key",
                        tint: aiViewModel.hasSavedAPIKey ? .green : .orange
                    )
                }
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            if aiViewModel.selectedPreset == .custom {
                VStack(alignment: .leading, spacing: 10) {
                    Text("已保存的自定义端点")
                        .font(.subheadline.weight(.semibold))

                    if aiViewModel.customProfiles.isEmpty {
                        Text("暂无已保存的自定义端点，可在下方新增（如 Ollama、vLLM、中转站等）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            VStack(spacing: 6) {
                                ForEach(aiViewModel.customProfiles) { profile in
                                    HStack {
                                        Button {
                                            aiViewModel.selectCustomProfile(id: profile.id)
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: aiViewModel.selectedCustomProfileID == profile.id ? "checkmark.circle.fill" : "circle")
                                                    .foregroundStyle(aiViewModel.selectedCustomProfileID == profile.id ? Color.accentColor : .secondary)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(profile.name)
                                                        .font(.subheadline.weight(.medium))
                                                    Text("\(profile.model) · \(profile.endpointURL)")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                }
                                                Spacer()
                                            }
                                        }
                                        .buttonStyle(.plain)

                                        Button(role: .destructive) {
                                            aiViewModel.deleteCustomProfile(id: profile.id)
                                        } label: {
                                            Image(systemName: "trash")
                                        }
                                        .buttonStyle(.borderless)
                                    }
                                    .padding(8)
                                    .background(Color(nsColor: .textBackgroundColor))
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                            }
                        }
                        .frame(maxHeight: 120)
                    }

                    Divider()

                    Text("新增自定义端点")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        TextField("端点名称（如本地 Ollama）", text: $newProfileName)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 170)
                        TextField("Endpoint URL", text: $newProfileURL)
                            .textFieldStyle(.roundedBorder)
                    }

                    HStack(spacing: 8) {
                        TextField("模型名称", text: $newProfileModel)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 170)

                        Picker("协议", selection: $newProfileWireFormat) {
                            ForEach(AIWireFormat.allCases, id: \.self) { format in
                                Text(format.displayName).tag(format)
                            }
                        }

                        Button("添加并切换") {
                            if aiViewModel.addCustomProfile(
                                name: newProfileName,
                                endpointURL: newProfileURL,
                                model: newProfileModel,
                                wireFormat: newProfileWireFormat
                            ) != nil {
                                newProfileName = ""
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(12)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            DisclosureGroup(
                isExpanded: $isPromptExpanded,
                content: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("解释 SQL 提示词（自动附带表结构与关系，不含原始数据行）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextEditor(text: $aiViewModel.explainPromptTemplate)
                            .font(.caption.monospaced())
                            .padding(6)
                            .frame(height: 68)
                            .background(Color(nsColor: .textBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                        Text("自然语言生成 SQL 提示词（支持 {{dialect}} 占位符）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextEditor(text: $aiViewModel.generatePromptTemplate)
                            .font(.caption.monospaced())
                            .padding(6)
                            .frame(height: 68)
                            .background(Color(nsColor: .textBackgroundColor))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                        HStack(spacing: 8) {
                            Button("保存提示词") {
                                aiViewModel.savePromptTemplates()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button("恢复默认") {
                                aiViewModel.resetPromptTemplates()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if let notice = aiViewModel.promptSavedNotice {
                                Text(notice)
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            }
                            Spacer()
                        }
                    }
                    .padding(.top, 8)
                },
                label: {
                    Text("提示词配置（解释 SQL / 生成 SQL）")
                        .font(.subheadline.weight(.semibold))
                }
            )
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(20)
        .frame(minWidth: 640, minHeight: isPromptExpanded ? 600 : (aiViewModel.selectedPreset == .custom ? 560 : 420))
    }
}

struct NaturalLanguageSQLSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var aiViewModel: AIAssistantViewModel
    let tables: [ImportedTable]
    let relationships: [TableRelationship]
    let dialect: SQLDialect
    let openSettings: () -> Void
    let applySQL: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("自然语言生成 SQL")
                        .font(.headline)
                    Text("描述你想查询的问题，系统会结合当前表结构生成只读 SQL，经校验和确认后填入编辑器。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }
            }

            HStack(spacing: 8) {
                StatusChip(
                    title: "\(aiViewModel.selectedPreset.displayName) · \(aiViewModel.modelName)",
                    systemImage: "cpu",
                    tint: .accentColor
                )

                StatusChip(
                    title: aiViewModel.hasSavedAPIKey ? "已配置 Key" : "未配置 Key",
                    systemImage: aiViewModel.hasSavedAPIKey ? "key.fill" : "key",
                    tint: aiViewModel.hasSavedAPIKey ? .green : .orange
                )

                Spacer()

                Button("前往 AI 配置") {
                    dismiss()
                    openSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let errorMessage = aiViewModel.errorMessage {
                StatusBanner(
                    title: "生成提示",
                    message: errorMessage,
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .red
                )
            }

            if let safetyWarning = aiViewModel.safetyWarning {
                StatusBanner(
                    title: "安全校验拦截",
                    message: safetyWarning,
                    systemImage: "shield.slash.fill",
                    tint: .orange
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("查询需求")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                TextEditor(text: $aiViewModel.questionText)
                    .font(.body)
                    .padding(6)
                    .frame(height: 96)
                    .background(Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                    }

                HStack(spacing: 10) {
                    Button {
                        Task {
                            await aiViewModel.generateSQL(
                                tables: tables,
                                relationships: relationships,
                                dialect: dialect
                            )
                        }
                    } label: {
                        Label("生成 SQL", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(aiViewModel.isLoading)

                    if aiViewModel.isLoading {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }

            if let generatedSQL = aiViewModel.generatedSQL {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("生成的 SQL")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if aiViewModel.isGeneratedSQLSafe {
                            StatusChip(title: "只读校验通过", systemImage: "checkmark.shield.fill", tint: .green)
                        }
                    }

                    Text(generatedSQL)
                        .font(.caption.monospaced())
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .textSelection(.enabled)

                    HStack {
                        Spacer()
                        Button("填入 SQL 编辑器") {
                            applySQL(generatedSQL)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!aiViewModel.isGeneratedSQLSafe)
                    }
                }
            }
        }
        .padding(20)
        .frame(minWidth: 580, minHeight: 380)
    }
}
