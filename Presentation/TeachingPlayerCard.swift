import SwiftUI

struct TeachingPlayerCard: View {
    @ObservedObject var player: TeachingPlayerViewModel
    let sqlText: String

    var body: some View {
        if let analysis = player.analysis {
            LabCard {
                VStack(alignment: .leading, spacing: 14) {
                    headerView(analysis: analysis)

                    if case let .mismatch(reason) = analysis.verificationStatus {
                        StatusBanner(
                            title: "教学模拟结果校验未通过",
                            message: "\(reason) 已禁用动态模拟，仅保留 DuckDB 真实查询结果。",
                            systemImage: "exclamationmark.triangle.fill",
                            tint: .orange
                        )
                    } else if analysis.plan.analysisStatus != .fullySupported {
                        StatusBanner(
                            title: "仅提供静态/降级提示",
                            message: analysis.plan.steps.first?.statusReason ?? "当前 SQL 暂不支持完整动态教学模拟。",
                            systemImage: "info.circle.fill",
                            tint: .blue
                        )
                    } else {
                        timelineControls
                        if let lineageSummary = player.lineageSummaryText {
                            lineageBanner(summary: lineageSummary)
                        }
                        if let step = player.currentStep {
                            stepDetailView(step: step)
                        }
                    }
                }
                .padding(16)
            }
        }
    }

    private func headerView(analysis: TeachingAnalysisResult) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("教学步骤演示")
                    .font(.headline)
                Text("按 SQL 逻辑处理顺序逐步查看输入、条件与输出变化。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            switch analysis.verificationStatus {
            case .verifiedConsistent:
                StatusChip(
                    title: "结果已与 DuckDB 校验一致",
                    systemImage: "checkmark.seal.fill",
                    tint: .green
                )
            case .mismatch:
                StatusChip(
                    title: "结果校验不一致",
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .orange
                )
            case .notApplicable:
                StatusChip(
                    title: analysis.plan.analysisStatus == .partial ? "静态降级" : "暂不支持模拟",
                    systemImage: "info.circle",
                    tint: .secondary
                )
            }
        }
    }

    private var timelineControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(player.steps.enumerated()), id: \.element.id) { index, step in
                        Button {
                            player.selectStep(at: index)
                        } label: {
                            HStack(spacing: 5) {
                                Text("\(index + 1)")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                Text(step.operation.rawValue)
                                    .font(.caption.weight(.medium))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                index == player.currentStepIndex
                                    ? Color.accentColor
                                    : Color(nsColor: .controlBackgroundColor)
                            )
                            .foregroundStyle(index == player.currentStepIndex ? Color.white : Color.primary)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    player.reset()
                } label: {
                    Label("重置", systemImage: "backward.end.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!player.canGoPrevious && !player.isPlaying)

                Button {
                    player.previousStep()
                } label: {
                    Label("上一步", systemImage: "chevron.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!player.canGoPrevious)

                Button {
                    player.togglePlay()
                } label: {
                    Label(player.isPlaying ? "暂停" : "播放", systemImage: player.isPlaying ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    player.nextStep()
                } label: {
                    Label("下一步", systemImage: "chevron.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!player.canGoNext)

                Spacer()

                Text("步骤 \(player.currentStepIndex + 1) / \(max(player.steps.count, 1))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func stepDetailView(step: TeachingStep) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(step.operation.rawValue)
                        .font(.caption.monospaced().weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    if let condition = step.condition, !condition.isEmpty {
                        Text(condition)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                if let explanation = step.explanation {
                    Text(explanation)
                        .font(.subheadline)
                }

                if let snippet = player.highlightedSQLSnippet(in: sqlText), !snippet.isEmpty {
                    Text(snippet)
                        .font(.caption.monospaced())
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("输入数据")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(player.inputSnapshots) { snapshot in
                        TeachingSnapshotGrid(
                            snapshot: snapshot,
                            highlights: player.inputRowHighlights,
                            isLineageHighlighted: { player.isLineageHighlighted($0) },
                            onSelectRow: { player.selectLineage(row: $0) }
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)

                if let outSnapshot = player.outputSnapshot {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("本步输出")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        TeachingSnapshotGrid(
                            snapshot: outSnapshot,
                            highlights: player.outputRowHighlights,
                            isLineageHighlighted: { player.isLineageHighlighted($0) },
                            onSelectRow: { player.selectLineage(row: $0) }
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
    }

    private func lineageBanner(summary: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                .font(.caption)
                .foregroundStyle(Color.accentColor)
            Text(summary)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer()
            Button("清除高亮") {
                player.clearLineageSelection()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct TeachingSnapshotGrid: View {
    let snapshot: TeachingRelationSnapshot
    let highlights: [String: TeachingRowHighlight]
    let isLineageHighlighted: (TeachingRow) -> Bool
    let onSelectRow: (TeachingRow) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(snapshot.name)
                    .font(.caption.weight(.medium))
                Spacer()
                Text("\(snapshot.rows.count) 行")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        ForEach(Array(snapshot.columns.enumerated()), id: \.offset) { _, col in
                            Text(col)
                                .font(.caption2.weight(.semibold))
                                .frame(width: 96, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                    }
                    .background(Color(nsColor: .controlBackgroundColor))

                    Divider()

                    ForEach(Array(snapshot.rows.prefix(50))) { row in
                        let highlight = highlights[row.id]
                        let lineageMatch = isLineageHighlighted(row)
                        Button {
                            onSelectRow(row)
                        } label: {
                            HStack(spacing: 0) {
                                ForEach(Array(row.values.enumerated()), id: \.offset) { _, val in
                                    Text(val ?? "NULL")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(val == nil ? .tertiary : .primary)
                                        .frame(width: 96, alignment: .leading)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .lineLimit(1)
                                }
                            }
                            .background(rowBackground(for: highlight, lineageMatch: lineageMatch))
                            .overlay(alignment: .leading) {
                                if lineageMatch {
                                    Rectangle()
                                        .fill(Color.accentColor)
                                        .frame(width: 3)
                                }
                            }
                        }
                        .buttonStyle(.plain)

                        Divider()
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            }
        }
    }

    private func rowBackground(for highlight: TeachingRowHighlight?, lineageMatch: Bool) -> Color {
        if lineageMatch {
            return Color.accentColor.opacity(0.18)
        }
        switch highlight {
        case .matched, .emitted:
            return Color.green.opacity(0.12)
        case .nullExtended:
            return Color.orange.opacity(0.14)
        case .filteredOut:
            return Color.red.opacity(0.10)
        case nil:
            return Color.clear
        }
    }
}
