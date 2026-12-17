# SQLVisualLab

[简体中文](README.md) | **English**

A **local-first** macOS native SQL visual learning and analysis desktop app built with **Swift + SwiftUI** and **DuckDB**.

**SQLVisualLab** helps beginners understand how SQL works step by step (`FROM` → `JOIN` → `WHERE` → `GROUP BY` → `HAVING` → `SELECT` → `DISTINCT` → `ORDER BY` → `LIMIT`), and helps developers inspect and explain complex SQL queries safely on local data.

---

## Core Principles

1. **Correctness over animation**: Every simulated result is cross-checked against real **DuckDB** execution. LLMs never fabricate intermediate or final query data.
2. **Honest degradation**: Unsupported SQL constructs (e.g., `WITH RECURSIVE`, `UNION`, window functions) clearly degrade to static/partial status instead of faking dynamic steps.
3. **Local-first & Read-only safety**: Imported CSV/DDL data stays on your machine. Only single read-only `SELECT` / `WITH` queries are permitted; DML/DDL/multi-statement queries are blocked before execution.
4. **Privacy-preserving AI**: AI features send **only schema metadata and logical relationships**—never raw CSV rows. API keys are stored in **macOS Keychain**.

---

## Features

- **Data Import & Schema Management**
  - One-click **Built-in Sample Datasets** (`departments`, `employees`, `projects` + starter SQL presets)
  - Multi-table **CSV import** with type inference (`text`, `integer`, `decimal`, `boolean`), CRLF support, and manual column type editing
  - **DDL (`CREATE TABLE`) import** with MySQL/PostgreSQL type mapping and foreign-key relationship detection
  - **Logical Relationships** (`1:1`, `1:N`, `N:M`) and local JSON **Project Save / Open**
- **SQL Workspace**
  - Dialect selector (`Auto`, `MySQL`, `PostgreSQL`) and local `.sql` file import
  - Read-only safety validator (`SQLParserService`) + in-memory **DuckDB** execution
  - **Query History** menu for quick recall and comparison
- **Deterministic Teaching Engine & Step Player**
  - Step-by-step simulation for `CTE (WITH)`, `FROM`, `INNER JOIN`, `LEFT JOIN`, `WHERE`, `GROUP BY`, aggregates (`COUNT`, `SUM`, `AVG`, `MIN`, `MAX`), `HAVING`, `SELECT`, `DISTINCT`, `ORDER BY` (with hidden sort key explanations), `LIMIT`, and `RESULT`
  - Play / Pause / Step Forward / Step Backward / Reset controls with SQL snippet highlighting and input/output row-level highlights
  - Automatic DuckDB result consistency verification
- **AI Assistant (Configurable & Schema-only)**
  - Supports **OpenAI (Responses API)**, **DeepSeek (Chat Completions)**, **Anthropic (Messages API)**, and **Custom Endpoints** (e.g. Ollama, vLLM, relays)
  - Per-provider Keychain API key storage, connection tester, and customizable system prompts for **Explain SQL** and **Natural Language → SQL**

---

## Download & Install

Download prebuilt macOS (Apple Silicon `arm64`) binaries directly from [GitHub Releases](https://github.com/yx-ghost/SQLVisualLab/releases):

- `SQLVisualLab-macOS-arm64.dmg` (drag `SQLVisualLab.app` into `Applications`)
- `SQLVisualLab-macOS-arm64.zip`

> **First-launch note**: Preview builds are currently unsigned. If macOS Gatekeeper blocks the first launch, right-click `SQLVisualLab.app` → **Open**, or run:
> ```bash
> xattr -cr /Applications/SQLVisualLab.app
> ```

---

## Requirements & Build

- **macOS 13.0+** (Apple Silicon `arm64` verified)
- **Xcode 16+ / 26+** (with Swift 6 & SwiftPM)

### Build & Run Tests

```bash
xcodebuild test \
  -project SQLVisualLab.xcodeproj \
  -scheme SQLVisualLab \
  -destination 'platform=macOS,arch=arm64' \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=YES
```

Or open `SQLVisualLab.xcodeproj` in Xcode and press `⌘R` to run / `⌘U` to test.

---

## Architecture

```text
SQLVisualLab
├── App             # App entry point & Info.plist
├── Presentation    # SwiftUI views (RootView, TeachingPlayerCard, AIAssistantSheet, SQLComparisonSheet)
├── Application     # ViewModels (CSVImport, Query, Relationship, TeachingPlayer, AIAssistant, SQLComparison)
├── Domain          # Pure models & protocols (Project, Schema, SQLParserService, SQLQueryAST, TeachingEngine, AIService)
├── Infrastructure  # Adapters (DuckDBEngine, SwiftSQLParserService, CSV/DDL/SQL Importers, ProjectRepository, KeychainStore, AI client)
└── Tests           # XCTest suite (48 unit & integration tests)
```

---

## Roadmap

- **v0.2.0**: Local DuckDB execution, CSV/DDL import, deterministic teaching simulator (`JOIN`/`WHERE`/`GROUP BY`/`HAVING`/`CTE`/`DISTINCT`), step player, query history, and multi-provider AI assistant.
- **v0.3.0 (Current)**: Formal Swift SQL AST parser (`SwiftSqlParser`) integration & AST-driven teaching engine, `IN`/`NOT IN` & correlated `EXISTS`/`NOT EXISTS` subquery simulation, side-by-side SQL comparison mode, and interactive row-lineage highlighting.
- **v0.4.0**: SQL editor syntax highlighting & autocomplete, `.xlsx` import, and learning notes export.
- **v1.0.0**: Interactive SQL practice exercises, Developer ID signing & notarization, and Universal binary distribution.

---

## License

[MIT License](LICENSE)
