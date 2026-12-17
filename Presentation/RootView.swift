import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @StateObject private var viewModel = CSVImportViewModel()
    @StateObject private var queryViewModel = QueryViewModel()
    @StateObject private var relationshipViewModel = RelationshipViewModel()
    @StateObject private var teachingPlayer = TeachingPlayerViewModel()
    @StateObject private var aiViewModel = AIAssistantViewModel()
    @StateObject private var comparisonViewModel = SQLComparisonViewModel()
    @State private var isImportingCSV = false
    @State private var isImportingSQL = false
    @State private var isOpeningProject = false
    @State private var isExportingProject = false
    @State private var isEditingRelationships = false
    @State private var isImportingDDL = false
    @State private var isShowingNLSQL = false
    @State private var isShowingAISettings = false
    @State private var isShowingComparison = false
    @State private var exportDocument: SQLVisualLabProjectFile?
    @State private var projectErrorMessage: String?

    private let projectRepository = ProjectRepository()

    var body: some View {
        VStack(spacing: 0) {
            AppHeader(
                hasSavedAPIKey: aiViewModel.hasSavedAPIKey,
                importCSV: { isImportingCSV = true },
                importDDL: { isImportingDDL = true },
                loadSampleData: { loadSampleDatasets() },
                openComparison: { isShowingComparison = true },
                openAISettings: { isShowingAISettings = true },
                openProject: { isOpeningProject = true },
                saveProject: { prepareProjectExport() }
            )

            Divider()

            if let projectErrorMessage {
                StatusBanner(
                    title: "项目文件",
                    message: projectErrorMessage,
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .red
                )
                .padding(.horizontal, 20)
                .padding(.top, 12)
            }

            HSplitView {
                DataSourceSidebar(
                    tables: viewModel.tables,
                    selectedTableName: viewModel.selectedTableName,
                    relationships: relationshipViewModel.relationships,
                    selectTable: { table in
                        viewModel.selectTable(named: table.name)
                        queryViewModel.load(table: table)
                    },
                    importCSV: {
                        isImportingCSV = true
                    },
                    updateColumnType: { table, columnName, type in
                        guard viewModel.updateColumnType(
                            tableName: table.name,
                            columnName: columnName,
                            type: type
                        ) != nil else { return }
                        guard let selectedTable = viewModel.selectedTable else { return }
                        _ = queryViewModel.restore(
                            tables: viewModel.tables,
                            selectedTableName: selectedTable.name
                        )
                    },
                    editRelationships: {
                        isEditingRelationships = true
                    }
                )
                .frame(minWidth: 240, idealWidth: 260, maxWidth: 300)

                WorkspaceView(
                    table: viewModel.selectedTable,
                    importError: viewModel.errorMessage,
                    queryViewModel: queryViewModel,
                    teachingPlayer: teachingPlayer,
                    aiViewModel: aiViewModel,
                    importCSV: { isImportingCSV = true },
                    loadSampleData: { loadSampleDatasets() },
                    importSQL: { isImportingSQL = true },
                    openNLSQL: { isShowingNLSQL = true },
                    explainCurrentSQL: {
                        Task {
                            await aiViewModel.explainSQL(
                                queryViewModel.sqlText,
                                tables: viewModel.tables,
                                relationships: relationshipViewModel.relationships,
                                dialect: queryViewModel.selectedDialect
                            )
                        }
                    }
                )
                .frame(minWidth: 680, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 1_040, minHeight: 700)
        .background(Color.labCanvas)
        .fileImporter(
            isPresented: $isImportingCSV,
            allowedContentTypes: [.commaSeparatedText, .text],
            allowsMultipleSelection: false
        ) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            if let table = viewModel.importCSV(from: url) {
                queryViewModel.load(table: table)
            }
        }
        .fileImporter(
            isPresented: $isImportingSQL,
            allowedContentTypes: [.sourceCode, .plainText],
            allowsMultipleSelection: false
        ) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            queryViewModel.importSQL(from: url)
        }
        .fileImporter(
            isPresented: $isOpeningProject,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            restoreProject(from: url)
        }
        .fileExporter(
            isPresented: $isExportingProject,
            document: exportDocument,
            contentType: .json,
            defaultFilename: "SQLVisualLab.json"
        ) { result in
            if case let .failure(error) = result {
                projectErrorMessage = "项目保存失败：\(error.localizedDescription)"
            } else {
                projectErrorMessage = nil
            }
        }
        .sheet(isPresented: $isEditingRelationships) {
            RelationshipEditorSheet(
                tables: viewModel.tables,
                relationshipViewModel: relationshipViewModel
            )
        }
        .sheet(isPresented: $isImportingDDL) {
            DDLImportSheet { ddlText in
                let imported = viewModel.importDDL(ddlText, relationshipViewModel: relationshipViewModel)
                guard !imported.isEmpty else { return false }
                _ = queryViewModel.restore(
                    tables: viewModel.tables,
                    selectedTableName: viewModel.selectedTableName
                )
                return true
            }
        }
        .sheet(isPresented: $isShowingNLSQL) {
            NaturalLanguageSQLSheet(
                aiViewModel: aiViewModel,
                tables: viewModel.tables,
                relationships: relationshipViewModel.relationships,
                dialect: queryViewModel.selectedDialect,
                openSettings: { isShowingAISettings = true },
                applySQL: { sql in
                    queryViewModel.sqlText = sql
                }
            )
        }
        .sheet(isPresented: $isShowingAISettings) {
            AISettingsSheet(aiViewModel: aiViewModel)
        }
        .sheet(isPresented: $isShowingComparison) {
            SQLComparisonSheet(
                viewModel: comparisonViewModel,
                tables: viewModel.tables,
                currentEditorSQL: queryViewModel.sqlText
            )
        }
        .onChange(of: queryViewModel.teachingAnalysis) { newAnalysis in
            teachingPlayer.load(newAnalysis)
        }
    }

    private func prepareProjectExport() {
        let document = ProjectDocument(
            tables: viewModel.tables,
            relationships: relationshipViewModel.relationships,
            selectedTableName: viewModel.selectedTableName
        )

        do {
            exportDocument = try SQLVisualLabProjectFile(data: projectRepository.encode(document))
            projectErrorMessage = nil
            isExportingProject = true
        } catch let error as LocalizedError {
            projectErrorMessage = error.errorDescription ?? "项目保存失败。"
        } catch {
            projectErrorMessage = "项目保存失败。"
        }
    }

    private func restoreProject(from url: URL) {
        do {
            let document = try projectRepository.load(from: url)
            viewModel.replaceTables(document.tables, selectedTableName: document.selectedTableName)
            relationshipViewModel.replaceRelationships(document.relationships)
            guard queryViewModel.restore(
                tables: document.tables,
                selectedTableName: viewModel.selectedTableName
            ) else {
                projectErrorMessage = queryViewModel.errorMessage ?? "项目查询上下文恢复失败。"
                return
            }
            projectErrorMessage = nil
        } catch let error as LocalizedError {
            projectErrorMessage = error.errorDescription ?? "项目打开失败。"
        } catch {
            projectErrorMessage = "项目打开失败。"
        }
    }

    private func loadSampleDatasets() {
        let pack = SampleDatasetPack.companyStarter
        viewModel.replaceTables(pack.tables, selectedTableName: pack.defaultSelectedTable)
        relationshipViewModel.replaceRelationships(pack.relationships)
        _ = queryViewModel.restore(tables: pack.tables, selectedTableName: pack.defaultSelectedTable)
        queryViewModel.sqlText = pack.starterSQL
        projectErrorMessage = nil
    }
}

private struct AppHeader: View {
    let hasSavedAPIKey: Bool
    let importCSV: () -> Void
    let importDDL: () -> Void
    let loadSampleData: () -> Void
    let openComparison: () -> Void
    let openAISettings: () -> Void
    let openProject: () -> Void
    let saveProject: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28)
                    .background(Color.accentColor.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                Text("SQL Visual Lab")
                    .font(.headline)

                Text("/")
                    .foregroundStyle(.tertiary)

                Text("查询与图解")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 8) {
                Label("本地处理", systemImage: "lock.shield.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.labContainer.opacity(0.8))
                    .clipShape(Capsule())

                Button(action: openComparison) {
                    Label("SQL 对比", systemImage: "arrow.left.arrow.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("并排对比两条 SQL 的执行步骤与结果差异")

                Button(action: openAISettings) {
                    Label("AI 配置", systemImage: hasSavedAPIKey ? "key.fill" : "key")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("配置 AI 模型、自定义端点与 Keychain API Key")

                Button(action: openProject) {
                    Label("打开项目", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("打开一个本地 SQL Visual Lab 项目")

                Button(action: saveProject) {
                    Label("保存项目", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("保存当前项目到本地文件")

                Button(action: loadSampleData) {
                    Label("加载示例数据", systemImage: "tray.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("加载内置的 departments、employees 与 projects 示例表")

                Button(action: importDDL) {
                    Label("导入 DDL", systemImage: "tablecells.badge.ellipsis")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("粘贴或导入 CREATE TABLE 语句生成表结构")

                Button(action: importCSV) {
                    Label("导入 CSV", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .help("导入一个本地 CSV 文件")
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 52)
        .background(.regularMaterial)
    }
}

private struct DataSourceSidebar: View {
    let tables: [ImportedTable]
    let selectedTableName: String?
    let relationships: [TableRelationship]
    let selectTable: (ImportedTable) -> Void
    let importCSV: () -> Void
    let updateColumnType: (ImportedTable, String, CSVColumnType) -> Void
    let editRelationships: () -> Void

    private var table: ImportedTable? {
        tables.first { $0.name == selectedTableName }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "已导入的数据源", count: tables.isEmpty ? nil : tables.count)

                if tables.isEmpty {
                    Text("导入 CSV 后，数据源会显示在这里。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 4) {
                        ForEach(tables, id: \.name) { table in
                            let isSelected = table.name == selectedTableName

                            Button {
                                selectTable(table)
                            } label: {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 8, height: 8)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(table.name)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)

                                        Text("CSV · \(table.columns.count) 列 · \(table.rows.count) 行")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer(minLength: 0)

                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(isSelected ? Color.accentColor.opacity(0.12) : Color.labContainer)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .stroke(
                                            isSelected
                                                ? Color.accentColor.opacity(0.45)
                                                : Color.labOutline,
                                            lineWidth: 1
                                        )
                                }
                            }
                            .buttonStyle(.plain)
                            .contentShape(Rectangle())
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("添加方式")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)

                Button(action: importCSV) {
                    Label("导入本地 CSV", systemImage: "arrow.up.doc.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                Text("当前版本在本机建立临时表，执行只读查询。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("数据结构")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)

                    Spacer()

                    if let table {
                        Text("\(table.columns.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.labContainer)
                            .clipShape(Capsule())
                    }
                }

                if let table {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(table.columns, id: \.name) { column in
                                HStack(spacing: 8) {
                                    Image(systemName: columnIcon(for: column.inferredType))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 16)

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(column.name)
                                            .font(.caption)
                                            .lineLimit(1)

                                        Menu {
                                            ForEach(CSVColumnType.allCases, id: \.self) { type in
                                                Button {
                                                    updateColumnType(table, column.name, type)
                                                } label: {
                                                    HStack {
                                                        Text(type.rawValue)
                                                        if type == column.inferredType {
                                                            Image(systemName: "checkmark")
                                                        }
                                                    }
                                                }
                                            }
                                        } label: {
                                            Text(column.inferredType.rawValue)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        .menuStyle(.borderlessButton)
                                        .fixedSize()
                                    }

                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(Color.labContainer.opacity(0.45))
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                } else {
                    Text("导入后显示字段和类型")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("表关系")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)

                    Spacer()

                    if !relationships.isEmpty {
                        Text("\(relationships.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.labContainer)
                            .clipShape(Capsule())
                    }
                }

                if relationships.isEmpty {
                    Text(tables.count >= 2 ? "尚未确认表之间的逻辑关系" : "导入至少两张表后设置关系")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(relationships) { relationship in
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text("\(relationship.sourceTableName).\(relationship.sourceColumnName)")
                                    .lineLimit(1)
                                Image(systemName: "arrow.right")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text("\(relationship.targetTableName).\(relationship.targetColumnName)")
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Text(relationship.type.displayName)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(Color.accentColor)
                            }
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.labContainer.opacity(0.45))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }

                Button(action: editRelationships) {
                    Label("管理表关系", systemImage: "arrow.triangle.branch")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(tables.count < 2)
            }

            Spacer(minLength: 8)

            VStack(alignment: .leading, spacing: 7) {
                Label("本地优先", systemImage: "lightbulb.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)

                Text("CSV 内容只在本机处理，不会自动上传到云端。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.labContainer)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.labOutline, lineWidth: 1)
            }
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.labSidebar)
    }

    private func columnIcon(for type: CSVColumnType) -> String {
        switch type {
        case .text: return "textformat"
        case .integer, .decimal: return "number"
        case .boolean: return "checkmark.square"
        }
    }
}

private struct SectionHeader: View {
    let title: String
    let count: Int?

    var body: some View {
        HStack {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            Spacer()

            if let count {
                Text("\(count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.labContainer)
                    .clipShape(Capsule())
            }
        }
    }
}

private struct WorkspaceView: View {
    let table: ImportedTable?
    let importError: String?
    @ObservedObject var queryViewModel: QueryViewModel
    @ObservedObject var teachingPlayer: TeachingPlayerViewModel
    @ObservedObject var aiViewModel: AIAssistantViewModel
    let importCSV: () -> Void
    let loadSampleData: () -> Void
    let importSQL: () -> Void
    let openNLSQL: () -> Void
    let explainCurrentSQL: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let importError {
                    StatusBanner(
                        title: "导入失败",
                        message: importError,
                        systemImage: "exclamationmark.triangle.fill",
                        tint: .red
                    )
                }

                if let table {
                    WorkspaceHeader(table: table)
                    QueryCard(
                        queryViewModel: queryViewModel,
                        isExplainingSQL: aiViewModel.isLoading,
                        importSQL: importSQL,
                        openNLSQL: openNLSQL,
                        explainCurrentSQL: explainCurrentSQL
                    )

                    if let aiError = aiViewModel.errorMessage {
                        StatusBanner(
                            title: "AI 解释失败",
                            message: aiError,
                            systemImage: "exclamationmark.triangle.fill",
                            tint: .orange
                        )
                    }

                    if let explanation = aiViewModel.explanationText {
                        LabCard {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Label("AI SQL 解释", systemImage: "text.bubble.fill")
                                        .font(.headline)
                                    Spacer()
                                    Button("收起") {
                                        aiViewModel.clearExplanation()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                Text(explanation)
                                    .font(.subheadline)
                                    .textSelection(.enabled)
                            }
                            .padding(16)
                        }
                    }

                    if let queryError = queryViewModel.errorMessage {
                        StatusBanner(
                            title: "查询未执行",
                            message: queryError,
                            systemImage: "exclamationmark.triangle.fill",
                            tint: .red
                        )
                    }

                    if queryViewModel.teachingAnalysis != nil {
                        TeachingPlayerCard(
                            player: teachingPlayer,
                            sqlText: queryViewModel.sqlText
                        )
                    }

                    if let result = queryViewModel.result {
                        ResultCard(
                            result: result,
                            canTraceLineage: teachingPlayer.isDynamicSimulationAvailable,
                            selectedRowIndex: teachingPlayer.selectedResultRowIndex,
                            onSelectRow: { index, values in
                                teachingPlayer.selectResultRowForLineage(at: index, matchingValues: values)
                            }
                        )
                    }

                    PreviewCard(table: table)
                } else {
                    EmptyWorkspace(importCSV: importCSV, loadSampleData: loadSampleData)
                }
            }
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity, alignment: .top)
            .padding(.horizontal, 28)
            .padding(.vertical, 30)
        }
        .background(Color.labCanvas)
    }
}

private struct WorkspaceHeader: View {
    let table: ImportedTable

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("查询与图解")
                .font(.title2.weight(.semibold))

            HStack(spacing: 8) {
                Text(table.name)
                    .font(.subheadline.weight(.medium))
                Text("·")
                    .foregroundStyle(.tertiary)
                Text("CSV")
                Text("·")
                    .foregroundStyle(.tertiary)
                Text("\(table.rows.count) 行 · \(table.columns.count) 列")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                StatusChip(title: "本地 DuckDB", systemImage: "internaldrive.fill", tint: .green)
                StatusChip(title: "只读查询", systemImage: "lock.fill", tint: .blue)
            }
            .padding(.top, 2)
        }
    }
}

private struct QueryCard: View {
    @ObservedObject var queryViewModel: QueryViewModel
    let isExplainingSQL: Bool
    let importSQL: () -> Void
    let openNLSQL: () -> Void
    let explainCurrentSQL: () -> Void

    var body: some View {
        LabCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("SQL 查询")
                                .font(.headline)
                            StatusChip(
                                title: "只读",
                                systemImage: "lock.fill",
                                tint: Color(nsColor: .secondaryLabelColor)
                            )
                        }
                        Text("输入一条 SQL，查看本地执行结果。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 8) {
                        Picker("方言", selection: $queryViewModel.selectedDialect) {
                            Text("自动").tag(SQLDialect.auto)
                            Text("MySQL").tag(SQLDialect.mysql)
                            Text("PostgreSQL").tag(SQLDialect.postgresql)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .frame(width: 108)

                        Button(action: importSQL) {
                            Label("打开 SQL", systemImage: "doc.text")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()

                        Button(action: explainCurrentSQL) {
                            Label("解释 SQL", systemImage: "text.bubble")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isExplainingSQL || queryViewModel.sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button(action: openNLSQL) {
                            Label("自然语言生成", systemImage: "wand.and.stars")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                    }
                }
                .padding(16)

                Divider()

                TextEditor(text: $queryViewModel.sqlText)
                    .font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .frame(minHeight: 150, maxHeight: 210)
                    .background(Color(nsColor: .textBackgroundColor))

                Divider()

                HStack(spacing: 10) {
                    Label("单条 SELECT / WITH · 最多 10,000 行", systemImage: "shield.checkered")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Menu {
                        ForEach(SampleDatasetPack.companyStarter.presets) { preset in
                            Button(preset.title) {
                                queryViewModel.sqlText = preset.sql
                            }
                        }
                    } label: {
                        Label("示例 SQL", systemImage: "sparkles")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    Menu {
                        if queryViewModel.history.isEmpty {
                            Text("暂无查询历史")
                        } else {
                            ForEach(queryViewModel.history.prefix(15)) { entry in
                                Button {
                                    queryViewModel.applyHistoryEntry(entry)
                                } label: {
                                    let prefix = entry.succeeded
                                        ? "✓ (\(entry.rowCount ?? 0)行)"
                                        : "✕"
                                    let snippet = entry.sql
                                        .replacingOccurrences(of: "\n", with: " ")
                                        .prefix(48)
                                    Text("\(prefix) \(snippet)")
                                }
                            }
                            Divider()
                            Button("清空历史", role: .destructive) {
                                queryViewModel.clearHistory()
                            }
                        }
                    } label: {
                        Label("历史", systemImage: "clock.arrow.circlepath")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    Button {
                        queryViewModel.execute()
                    } label: {
                        Label("执行查询", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .fixedSize()
                    .disabled(queryViewModel.sqlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                }
                .padding(12)
            }
        }
    }
}

private struct ResultCard: View {
    let result: QueryResult
    let canTraceLineage: Bool
    let selectedRowIndex: Int?
    let onSelectRow: ((Int, [String?]) -> Void)?

    var body: some View {
        LabCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("查询结果")
                            .font(.headline)
                        Text(canTraceLineage ? "来自本地 DuckDB 的确定性执行结果 · 点击行可反查教学步骤血缘" : "来自本地 DuckDB 的确定性执行结果")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text("\(result.rows.count) 行 · \(result.columns.count) 列")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(16)

                Divider()

                QueryResultGrid(
                    result: result,
                    canTraceLineage: canTraceLineage,
                    selectedRowIndex: selectedRowIndex,
                    onSelectRow: onSelectRow
                )
                    .frame(minHeight: 90, maxHeight: 300)
            }
        }
    }
}

private struct PreviewCard: View {
    let table: ImportedTable

    var body: some View {
        LabCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("数据预览")
                            .font(.headline)
                        Text("导入文件的前 8 行")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Image(systemName: "tablecells")
                        .foregroundStyle(.secondary)
                }
                .padding(16)

                Divider()

                ScrollView([.horizontal, .vertical]) {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                        GridRow {
                            ForEach(table.columns, id: \.name) { column in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(column.name).bold()
                                    Text(column.inferredType.rawValue)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        ForEach(Array(table.rows.prefix(8).enumerated()), id: \.offset) { _, row in
                            GridRow {
                                ForEach(Array(row.enumerated()), id: \.offset) { _, value in
                                    Text(value.isEmpty ? "∅" : value)
                                        .textSelection(.enabled)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .padding(16)
                }
                .frame(minHeight: 120, maxHeight: 280)
            }
        }
    }
}

private struct QueryResultGrid: View {
    let result: QueryResult
    let canTraceLineage: Bool
    let selectedRowIndex: Int?
    let onSelectRow: ((Int, [String?]) -> Void)?

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    if canTraceLineage {
                        Text("血缘")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(result.columns, id: \.self) { column in
                        Text(column).bold()
                    }
                }

                ForEach(Array(result.rows.enumerated()), id: \.offset) { rowIndex, row in
                    let isSelected = selectedRowIndex == rowIndex
                    GridRow {
                        if canTraceLineage {
                            Button {
                                onSelectRow?(rowIndex, row)
                            } label: {
                                Image(systemName: isSelected ? "scope" : "arrow.uturn.backward.circle")
                                    .font(.caption)
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("反查该结果行在教学步骤中的来源")
                        }
                        ForEach(Array(row.enumerated()), id: \.offset) { _, value in
                            Text(value ?? "∅")
                                .textSelection(.enabled)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 2)
                    .background(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .padding(16)
        }
    }
}

struct StatusChip: View {
    let title: String
    let systemImage: String
    let tint: Color

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(tint.opacity(0.1))
            .clipShape(Capsule())
    }
}

struct StatusBanner: View {
    let title: String
    let message: String
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .background(tint.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(tint.opacity(0.25), lineWidth: 1)
        }
    }
}

private struct EmptyWorkspace: View {
    let importCSV: () -> Void
    let loadSampleData: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text("开始一个本地 SQL 学习项目")
                    .font(.largeTitle.weight(.semibold))
                Text("导入 CSV 或直接加载内置示例表，SQL Visual Lab 会在本机建立临时表，并提供只读 SQL 查询、教学步骤演示和结果预览。")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 12) {
                Button(action: loadSampleData) {
                    Label("加载内置示例数据（推荐体验）", systemImage: "tray.and.arrow.down.fill")
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button(action: importCSV) {
                    Label("导入本地 CSV 文件", systemImage: "arrow.up.doc")
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            HStack(spacing: 12) {
                EmptyStateFact(icon: "lock.shield", title: "本地处理", detail: "数据不自动上传")
                EmptyStateFact(icon: "doc.text.magnifyingglass", title: "只读查询", detail: "拒绝危险语句")
                EmptyStateFact(icon: "tablecells", title: "快速预览", detail: "查看字段和类型")
            }
        }
        .padding(28)
        .frame(maxWidth: 700, alignment: .leading)
        .background(Color.labContainer)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.labOutline, lineWidth: 1)
        }
        .frame(maxWidth: .infinity, minHeight: 420, alignment: .center)
    }
}

private struct EmptyStateFact: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
            Text(title)
                .font(.caption.weight(.semibold))
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RelationshipEditorSheet: View {
    let tables: [ImportedTable]
    @ObservedObject var relationshipViewModel: RelationshipViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var sourceTableName = ""
    @State private var sourceColumnName = ""
    @State private var targetTableName = ""
    @State private var targetColumnName = ""
    @State private var relationshipType: RelationshipType = .oneToMany

    private var sourceTable: ImportedTable? {
        tables.first { $0.name == sourceTableName }
    }

    private var targetTable: ImportedTable? {
        tables.first { $0.name == targetTableName }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("管理表关系")
                        .font(.title2.weight(.semibold))
                    Text("关系由你确认，仅用于当前学习会话。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("完成") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(20)

            Divider()

            Form {
                Section("添加关系") {
                    Picker("源表", selection: $sourceTableName) {
                        Text("请选择源表").tag("")
                        ForEach(tables, id: \.name) { table in
                            Text(table.name).tag(table.name)
                        }
                    }

                    Picker("源字段", selection: $sourceColumnName) {
                        Text("请选择源字段").tag("")
                        ForEach(sourceTable?.columns ?? [], id: \.name) { column in
                            Text(column.name).tag(column.name)
                        }
                    }

                    Picker("目标表", selection: $targetTableName) {
                        Text("请选择目标表").tag("")
                        ForEach(tables, id: \.name) { table in
                            Text(table.name).tag(table.name)
                        }
                    }

                    Picker("目标字段", selection: $targetColumnName) {
                        Text("请选择目标字段").tag("")
                        ForEach(targetTable?.columns ?? [], id: \.name) { column in
                            Text(column.name).tag(column.name)
                        }
                    }

                    Picker("关系类型", selection: $relationshipType) {
                        ForEach(RelationshipType.allCases, id: \.self) { type in
                            Text(type.displayName).tag(type)
                        }
                    }

                    if let errorMessage = relationshipViewModel.errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    Button {
                        let added = relationshipViewModel.addRelationship(
                            sourceTableName: sourceTableName,
                            sourceColumnName: sourceColumnName,
                            targetTableName: targetTableName,
                            targetColumnName: targetColumnName,
                            type: relationshipType,
                            tables: tables
                        )
                        if added {
                            sourceColumnName = ""
                            targetColumnName = ""
                            relationshipViewModel.clearError()
                        }
                    } label: {
                        Label("添加关系", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                }

                Section("已确认的关系") {
                    if relationshipViewModel.relationships.isEmpty {
                        Text("还没有已确认的关系。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(relationshipViewModel.relationships) { relationship in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(relationship.sourceTableName).\(relationship.sourceColumnName)")
                                        .font(.body.monospaced())
                                    Text("\(relationship.targetTableName).\(relationship.targetColumnName)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Text(relationship.type.displayName)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Color.accentColor)

                                Button(role: .destructive) {
                                    relationshipViewModel.removeRelationship(relationship)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .help("删除这条关系")
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .onChange(of: sourceTableName) { _ in
                sourceColumnName = sourceTable?.columns.first?.name ?? ""
                relationshipViewModel.clearError()
            }
            .onChange(of: targetTableName) { _ in
                targetColumnName = targetTable?.columns.first?.name ?? ""
                relationshipViewModel.clearError()
            }
            .onAppear {
                if sourceTableName.isEmpty {
                    sourceTableName = tables.first?.name ?? ""
                    sourceColumnName = sourceTable?.columns.first?.name ?? ""
                }
                if targetTableName.isEmpty {
                    targetTableName = tables.dropFirst().first?.name ?? ""
                    targetColumnName = targetTable?.columns.first?.name ?? ""
                }
            }
        }
        .frame(minWidth: 560, minHeight: 520)
    }
}

private struct DDLImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var ddlText = """
    CREATE TABLE users (
        id BIGINT PRIMARY KEY,
        name VARCHAR(100) NOT NULL,
        is_active BOOLEAN
    );
    """
    @State private var errorMessage: String?

    let onImport: (String) -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("导入 DDL 建表语句")
                        .font(.headline)
                    Text("支持 MySQL / PostgreSQL 常见 CREATE TABLE 语句与外键关系识别。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }
            }

            if let errorMessage {
                StatusBanner(
                    title: "DDL 解析失败",
                    message: errorMessage,
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .red
                )
            }

            TextEditor(text: $ddlText)
                .font(.system(.body, design: .monospaced))
                .padding(8)
                .frame(minHeight: 240)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.labOutline, lineWidth: 1)
                }

            HStack {
                Spacer()
                Button("导入表结构") {
                    if onImport(ddlText) {
                        dismiss()
                    } else {
                        errorMessage = "未检测到有效的 CREATE TABLE 语句，请检查语法。"
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(ddlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 420)
    }
}

struct LabCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .background(Color.labContainer)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.labOutline, lineWidth: 1)
            }
    }
}

private struct SQLVisualLabProjectFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    static var writableContentTypes: [UTType] { [.json] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private extension Color {
    static var labCanvas: Color {
        Color(nsColor: .windowBackgroundColor)
    }

    static var labSidebar: Color {
        Color(nsColor: .underPageBackgroundColor)
    }

    static var labContainer: Color {
        Color(nsColor: .controlBackgroundColor)
    }

    static var labOutline: Color {
        Color(nsColor: .separatorColor)
    }
}

