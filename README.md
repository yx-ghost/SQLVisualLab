# SQLVisualLab

**简体中文** | [English](README.en.md)

一款**本地优先（Local-First）**的 macOS 原生 SQL 可视化学习与分析桌面应用，基于 **Swift + SwiftUI** 与 **DuckDB** 构建。

**SQLVisualLab** 既能帮助初学者按 SQL 逻辑顺序（`FROM` → `JOIN` → `WHERE` → `GROUP BY` → `HAVING` → `SELECT` → `DISTINCT` → `ORDER BY` → `LIMIT`）看懂每一步的数据变化，也帮助开发者安全地分析、拆解和解释复杂 SQL。

---

## 核心原则

1. **正确性优先于动画效果**：所有模拟结果都会与本地 **DuckDB** 真实执行结果自动交叉校验；LLM 绝不编造中间数据或查询结果。
2. **诚实降级**：暂不支持动态模拟的语法（如 `WITH RECURSIVE`、`UNION`、窗口函数）会明确标记为静态/部分支持状态，绝不伪造完整动画。
3. **本地优先与只读安全**：导入的 CSV / DDL 数据始终留在本地设备；仅允许单条只读 `SELECT` / `WITH` 查询，执行前自动拦截 DML、DDL 与多语句。
4. **隐私保护的 AI 能力**：AI 请求**仅发送表结构（Schema）和逻辑关系**，绝不发送原始数据行；API Key 按提供商独立保存在 **macOS Keychain** 中。

---

## 功能特性

- **数据导入与 Schema 管理**
  - 一键加载**内置示例数据集**（`departments`、`employees`、`projects` 三张表及教学预设 SQL）
  - 多表 **CSV 导入**，支持类型自动推断（文本 / 整数 / 小数 / 布尔）、CRLF 换行兼容与手动修正字段类型
  - **DDL（`CREATE TABLE`）导入**，支持常见 MySQL / PostgreSQL 字段类型映射与外键关系识别
  - 支持 `1:1`、`1:N`、`N:M` **逻辑关系管理**，以及本地 JSON **项目保存与打开**
- **SQL 查询工作区**
  - 方言选择器（`自动` / `MySQL` / `PostgreSQL`）与本地 `.sql` 文件导入
  - 只读安全校验（`SQLParserService`）+ 内存 **DuckDB** 引擎执行
  - **查询历史记录**菜单，支持快速回填与清空
- **确定性教学引擎与步进播放器**
  - 基于正式 Swift SQL AST Parser（`SwiftSqlParser`）映射领域查询 AST，驱动 `CTE (WITH)`、`FROM`、`INNER JOIN`、`LEFT JOIN`、`WHERE`（含 `IN`/`NOT IN` 与关联 `EXISTS`/`NOT EXISTS` 子查询）、`GROUP BY`、聚合函数（`COUNT` / `SUM` / `AVG` / `MIN` / `MAX`）、`HAVING`、`SELECT`、`DISTINCT`、`ORDER BY`（含隐藏排序键教学说明）、`LIMIT` 与 `RESULT` 的逐步模拟
  - 支持播放 / 暂停 / 上一步 / 下一步 / 重置、SQL 片段高亮、输入输出行级高亮与**结果行血缘反查高亮**
  - 支持**SQL 对比模式**（并排对比 `INNER JOIN vs LEFT JOIN`、`WHERE vs HAVING` 或自定义 SQL 的结果行差异与步骤变化）
  - 自动执行 DuckDB 结果一致性校验
- **AI 助手（支持多协议与自定义端点）**
  - 兼容 **OpenAI (Responses API)**、**DeepSeek (Chat Completions)**、**Anthropic (Messages API)** 及**自定义端点**（如 Ollama、vLLM、中转服务等）
  - 支持按提供商独立存储在 macOS Keychain、一键「测试连接」、以及软件内自定义「解释 SQL」和「自然语言生成 SQL」系统提示词

---

## 下载与安装

前往 [GitHub Releases](https://github.com/yx-ghost/SQLVisualLab/releases) 直接下载打包好的 macOS（Apple Silicon `arm64`）安装镜像：

- `SQLVisualLab-macOS-arm64.dmg`（推荐：打开后拖入 `Applications` 即可）
- `SQLVisualLab-macOS-arm64.zip`

> **首次打开提示**：当前预览版暂未接入 Apple Developer ID 签名公证。首次打开若遇系统安全提示，请**右键点击应用 → 打开**，或在终端执行：
> ```bash
> xattr -cr /Applications/SQLVisualLab.app
> ```

---

## 环境要求与构建

- **macOS 13.0+**（已验证 Apple Silicon `arm64`）
- **Xcode 16+ / 26+**（Swift 6 & SwiftPM）

### 运行测试

```bash
xcodebuild test \
  -project SQLVisualLab.xcodeproj \
  -scheme SQLVisualLab \
  -destination 'platform=macOS,arch=arm64' \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=YES
```

或直接在 Xcode 中打开 `SQLVisualLab.xcodeproj`，按 `⌘R` 运行应用、`⌘U` 运行测试。

---

## 项目架构

```text
SQLVisualLab
├── App             # 应用入口与 Info.plist
├── Presentation    # SwiftUI 界面层（RootView、TeachingPlayerCard、AIAssistantSheet、SQLComparisonSheet）
├── Application     # 视图模型与业务编排（CSVImport、Query、Relationship、TeachingPlayer、AIAssistant、SQLComparison）
├── Domain          # 纯领域模型与协议（Project、Schema、SQLParserService、SQLQueryAST、TeachingEngine、AIService）
├── Infrastructure  # 基础设施适配器（DuckDBEngine、SwiftSQLParserService、CSV/DDL/SQL 导入器、ProjectRepository、KeychainStore、AI 客户端）
└── Tests           # XCTest 自动化测试集（48 项单元测试与集成测试）
```

---

## 迭代规划

- **v0.2.0**：本地 DuckDB 执行、CSV/DDL 导入、确定性教学模拟器（`JOIN`/`WHERE`/`GROUP BY`/`HAVING`/`CTE`/`DISTINCT`）、步进播放器、查询历史与多协议 AI 助手。
- **v0.3.0（当前版本）**：接入正式 Swift SQL AST Parser（`SwiftSqlParser`）并实现 AST 驱动教学引擎、支持 `IN`/`NOT IN` 与关联 `EXISTS`/`NOT EXISTS` 子查询模拟、SQL 对比模式（`INNER JOIN vs LEFT JOIN`、`WHERE vs HAVING`）、结果行血缘反查高亮。
- **v0.4.0**：SQL 编辑器语法高亮与表/字段自动补全、`.xlsx` 导入、学习笔记导出。
- **v1.0.0**：交互式 SQL 练习题库、Developer ID 签名公证与 Universal 二进制分发。

---

## 开源协议

[MIT License](LICENSE)
