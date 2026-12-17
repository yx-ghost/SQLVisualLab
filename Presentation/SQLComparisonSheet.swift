import SwiftUI

struct SQLComparisonSheet: View {
    @ObservedObject var viewModel: SQLComparisonViewModel
    let tables: [ImportedTable]
    let currentEditorSQL: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("SQL 对比模式")
                        .font(.headline)
                    Text("并排对比两条只读 SQL 的执行步骤、行数及具体结果差异。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 16)

                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
                    .fixedSize()
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 8) {
                ForEach(SQLComparisonViewModel.builtInPresets) { preset in
                    Button(preset.title) {
                        viewModel.applyPreset(preset)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }

                if !currentEditorSQL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("填入当前 SQL 到左侧 A") {
                        viewModel.leftSQL = currentEditorSQL
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
                }

                Spacer(minLength: 12)

                Picker("方言", selection: $viewModel.dialect) {
                    Text("自动").tag(SQLDialect.auto)
                    Text("MySQL").tag(SQLDialect.mysql)
                    Text("PostgreSQL").tag(SQLDialect.postgresql)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
                .fixedSize()

                Button {
                    viewModel.runComparison(tables: tables)
                } label: {
                    Label("执行对比", systemImage: "arrow.left.arrow.right")
                }
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .disabled(viewModel.isRunning)
            }

            HStack(alignment: .top, spacing: 12) {
                sqlInputPane(title: "SQL A", text: $viewModel.leftSQL)
                sqlInputPane(title: "SQL B", text: $viewModel.rightSQL)
            }
            .frame(height: 140)

            if let report = viewModel.report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        summaryBanner(report: report)

                        if !report.stepSummaries.isEmpty {
                            stepComparisonCard(summaries: report.stepSummaries)
                        }

                        HStack(alignment: .top, spacing: 12) {
                            sideResultCard(
                                side: report.left,
                                highlightRows: Set(report.rowDiff?.onlyInLeftRows ?? []),
                                diffBadge: "仅 A 出现"
                            )
                            sideResultCard(
                                side: report.right,
                                highlightRows: Set(report.rowDiff?.onlyInRightRows ?? []),
                                diffBadge: "仅 B 出现"
                            )
                        }
                    }
                }
            } else {
                Spacer()
                HStack {
                    Spacer()
                    Text("选择一个对比预设或编辑两条 SQL，点击「执行对比」查看结果与步骤差异。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                Spacer()
            }
        }
        .padding(18)
        .frame(minWidth: 880, minHeight: 620)
    }

    private func sqlInputPane(title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextEditor(text: text)
                .font(.system(.caption, design: .monospaced))
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                }
        }
    }

    private func summaryBanner(report: SQLComparisonReport) -> some View {
        Group {
            if let diff = report.rowDiff {
                if diff.areResultsIdentical {
                    StatusBanner(
                        title: "两条 SQL 结果完全一致",
                        message: "均返回 \(diff.leftRowCount) 行，列名与行集合完全相同。",
                        systemImage: "checkmark.seal.fill",
                        tint: .green
                    )
                } else if !diff.columnsEqual {
                    StatusBanner(
                        title: "输出列结构不同",
                        message: "SQL A 返回 \(diff.leftRowCount) 行，SQL B 返回 \(diff.rightRowCount) 行；由于列名不同，按各自列展示结果。",
                        systemImage: "arrow.left.arrow.right.circle.fill",
                        tint: .orange
                    )
                } else {
                    StatusBanner(
                        title: "检测到结果差异",
                        message: "SQL A: \(diff.leftRowCount) 行 · SQL B: \(diff.rightRowCount) 行 · 共有 \(diff.commonRowCount) 行 · 仅 A 有 \(diff.onlyInLeftRows.count) 行 · 仅 B 有 \(diff.onlyInRightRows.count) 行。",
                        systemImage: "arrow.left.arrow.right.circle.fill",
                        tint: .blue
                    )
                }
            } else {
                StatusBanner(
                    title: "部分查询未成功执行",
                    message: report.left.errorMessage ?? report.right.errorMessage ?? "请检查 SQL 语法或表名。",
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .red
                )
            }
        }
    }

    private func stepComparisonCard(summaries: [SQLComparisonStepSummary]) -> some View {
        LabCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("教学步骤流程对比")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ForEach(summaries) { item in
                    HStack(spacing: 12) {
                        Text(item.stepLabel)
                            .font(.caption2.monospaced().weight(.semibold))
                            .frame(width: 140, alignment: .leading)
                        Text(item.leftDetail)
                            .font(.caption2.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(item.rightDetail)
                            .font(.caption2.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(12)
        }
    }

    private func sideResultCard(
        side: SQLComparisonSideResult,
        highlightRows: Set<[String?]>,
        diffBadge: String
    ) -> some View {
        LabCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(side.label)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if let res = side.queryResult {
                        Text("\(res.rows.count) 行")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if let error = side.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if let res = side.queryResult {
                    ScrollView(.horizontal) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 0) {
                                ForEach(res.columns, id: \.self) { col in
                                    Text(col)
                                        .font(.caption2.weight(.semibold))
                                        .frame(width: 96, alignment: .leading)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 5)
                                }
                            }
                            .background(Color(nsColor: .controlBackgroundColor))

                            Divider()

                            ForEach(Array(res.rows.prefix(40).enumerated()), id: \.offset) { _, row in
                                let isDiff = highlightRows.contains(row)
                                HStack(spacing: 0) {
                                    ForEach(Array(row.enumerated()), id: \.offset) { _, val in
                                        Text(val ?? "NULL")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(val == nil ? .tertiary : .primary)
                                            .frame(width: 96, alignment: .leading)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 4)
                                            .lineLimit(1)
                                    }
                                }
                                .background(isDiff ? Color.orange.opacity(0.16) : Color.clear)
                                .help(isDiff ? diffBadge : "")
                                Divider()
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                    }
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
