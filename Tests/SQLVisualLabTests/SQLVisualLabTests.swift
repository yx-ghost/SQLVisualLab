import XCTest
@testable import SQLVisualLab

final class SQLVisualLabTests: XCTestCase {
    func testMySQLSelectWithTrailingSemicolonIsSupported() {
        let result = ConservativeSQLParserService().parse(
            "SELECT name FROM employees;",
            dialect: .mysql
        )

        XCTAssertEqual(result.dialect, .mysql)
        XCTAssertEqual(result.statementKind, .select)
        XCTAssertEqual(result.normalizedSQL, "SELECT name FROM employees")
        XCTAssertEqual(result.status, .supported)
    }

    func testPostgreSQLCTEIsSupported() {
        let result = ConservativeSQLParserService().parse(
            "WITH active AS (SELECT * FROM employees) SELECT * FROM active;",
            dialect: .postgresql
        )

        XCTAssertEqual(result.dialect, .postgresql)
        XCTAssertEqual(result.statementKind, .with)
        XCTAssertEqual(result.status, .supported)
    }

    func testDMLReturnsExplicitUnsupportedReason() {
        let result = ConservativeSQLParserService().parse(
            "DELETE FROM employees",
            dialect: .auto
        )

        guard case let .unsupported(reason) = result.status else {
            return XCTFail("DML must be unsupported")
        }
        XCTAssertFalse(reason.isEmpty)
    }

    func testMultipleStatementsAreRejected() {
        let result = ConservativeSQLParserService().parse(
            "SELECT 1; SELECT 2",
            dialect: .auto
        )

        XCTAssertEqual(result.status, .unsupported(reason: "不允许执行多条 SQL 语句。"))
    }

    func testKeywordsInsideStringDoNotTriggerDangerousStatement() {
        let result = ConservativeSQLParserService().parse(
            "SELECT 'DELETE; UPDATE' AS message",
            dialect: .mysql
        )

        XCTAssertEqual(result.status, .supported)
    }

    func testCSVTableLoadsAndQueryReturnsExpectedRows() throws {
        let table = ImportedTable(
            name: "employees",
            columns: [
                CSVColumn(name: "id", inferredType: .integer),
                CSVColumn(name: "name", inferredType: .text),
                CSVColumn(name: "active", inferredType: .boolean)
            ],
            rows: [
                ["1", "Ada", "true"],
                ["2", "Grace", "false"]
            ]
        )

        let engine = try DuckDBEngine()
        try engine.load(table: table)
        let result = try engine.query(
            "SELECT name FROM employees WHERE active = true;"
        )

        XCTAssertEqual(result.columns, ["name"])
        XCTAssertEqual(result.rows, [["Ada"]])

        let aggregateResult = try engine.query("SELECT SUM(id) AS total FROM employees")
        XCTAssertEqual(aggregateResult.columns, ["total"])
        XCTAssertEqual(aggregateResult.rows, [["3"]])
    }

    func testDuckDBEngineSupportsQueryAcrossTwoLoadedTables() throws {
        let departments = ImportedTable(
            name: "departments",
            columns: [
                CSVColumn(name: "id", inferredType: .integer),
                CSVColumn(name: "name", inferredType: .text)
            ],
            rows: [
                ["10", "技术部"],
                ["20", "产品部"]
            ]
        )
        let employees = ImportedTable(
            name: "employees",
            columns: [
                CSVColumn(name: "name", inferredType: .text),
                CSVColumn(name: "dept_id", inferredType: .integer)
            ],
            rows: [
                ["张三", "10"],
                ["李四", "20"]
            ]
        )

        let engine = try DuckDBEngine()
        try engine.load(table: departments)
        try engine.load(table: employees)

        let result = try engine.query(
            """
            SELECT d.name, e.name
            FROM departments d
            INNER JOIN employees e ON d.id = e.dept_id
            ORDER BY d.id
            """
        )

        XCTAssertEqual(result.columns, ["name", "name_1"])
        XCTAssertEqual(result.rows, [["技术部", "张三"], ["产品部", "李四"]])
    }

    @MainActor
    func testCSVImportViewModelKeepsMultipleTablesAndSelection() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sqlvl-multiple-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let departmentsURL = directory.appendingPathComponent("departments.csv")
        let employeesURL = directory.appendingPathComponent("employees.csv")
        try Data("id,name\n10,技术部\n".utf8).write(to: departmentsURL)
        try Data("name,dept_id\n张三,10\n".utf8).write(to: employeesURL)

        let viewModel = CSVImportViewModel()
        XCTAssertNotNil(viewModel.importCSV(from: departmentsURL))
        XCTAssertNotNil(viewModel.importCSV(from: employeesURL))

        XCTAssertEqual(viewModel.tables.map(\.name), ["departments", "employees"])
        XCTAssertEqual(viewModel.selectedTable?.name, "employees")

        viewModel.selectTable(named: "departments")
        XCTAssertEqual(viewModel.selectedTable?.name, "departments")
    }

    @MainActor
    func testCSVImportViewModelUpdatesColumnTypeAndRejectsInvalidValues() {
        let viewModel = CSVImportViewModel()
        viewModel.replaceTables(
            [
                ImportedTable(
                    name: "metrics",
                    columns: [CSVColumn(name: "value", inferredType: .text)],
                    rows: [["42"], ["not-a-number"]]
                )
            ],
            selectedTableName: "metrics"
        )

        XCTAssertNil(
            viewModel.updateColumnType(
                tableName: "metrics",
                columnName: "value",
                type: .integer
            )
        )
        XCTAssertEqual(viewModel.selectedTable?.columns.first?.inferredType, .text)
        XCTAssertEqual(viewModel.errorMessage, "字段中存在无法转换为integer的值，请先检查数据。")

        viewModel.replaceTables(
            [
                ImportedTable(
                    name: "metrics",
                    columns: [CSVColumn(name: "value", inferredType: .text)],
                    rows: [["42"], ["7"]]
                )
            ],
            selectedTableName: "metrics"
        )
        XCTAssertNotNil(
            viewModel.updateColumnType(
                tableName: "metrics",
                columnName: "value",
                type: .integer
            )
        )
        XCTAssertEqual(viewModel.selectedTable?.columns.first?.inferredType, .integer)
    }

    @MainActor
    func testUpdatedColumnTypeIsUsedWhenQueryContextIsRebuilt() {
        let importViewModel = CSVImportViewModel()
        importViewModel.replaceTables(
            [
                ImportedTable(
                    name: "metrics",
                    columns: [CSVColumn(name: "value", inferredType: .text)],
                    rows: [["2"], ["10"]]
                )
            ],
            selectedTableName: "metrics"
        )
        XCTAssertNotNil(
            importViewModel.updateColumnType(
                tableName: "metrics",
                columnName: "value",
                type: .integer
            )
        )

        let queryViewModel = QueryViewModel()
        XCTAssertTrue(
            queryViewModel.restore(
                tables: importViewModel.tables,
                selectedTableName: importViewModel.selectedTableName
            )
        )
        queryViewModel.sqlText = "SELECT value FROM metrics WHERE value > 5 ORDER BY value"
        queryViewModel.execute()

        XCTAssertNil(queryViewModel.errorMessage)
        XCTAssertEqual(queryViewModel.result?.rows, [["10"]])
    }

    @MainActor
    func testRelationshipViewModelAddsRejectsDuplicateAndRemovesRelationship() {
        let tables = [
            ImportedTable(
                name: "departments",
                columns: [CSVColumn(name: "id", inferredType: .integer)],
                rows: []
            ),
            ImportedTable(
                name: "employees",
                columns: [CSVColumn(name: "dept_id", inferredType: .integer)],
                rows: []
            )
        ]
        let viewModel = RelationshipViewModel()

        XCTAssertTrue(
            viewModel.addRelationship(
                sourceTableName: "departments",
                sourceColumnName: "id",
                targetTableName: "employees",
                targetColumnName: "dept_id",
                type: .oneToMany,
                tables: tables
            )
        )
        XCTAssertEqual(viewModel.relationships.count, 1)

        XCTAssertFalse(
            viewModel.addRelationship(
                sourceTableName: "departments",
                sourceColumnName: "id",
                targetTableName: "employees",
                targetColumnName: "dept_id",
                type: .oneToMany,
                tables: tables
            )
        )
        XCTAssertEqual(viewModel.relationships.count, 1)
        XCTAssertEqual(viewModel.errorMessage, "这条表关系已经存在。")

        if let relationship = viewModel.relationships.first {
            viewModel.removeRelationship(relationship)
        }
        XCTAssertTrue(viewModel.relationships.isEmpty)
    }

    @MainActor
    func testRelationshipViewModelRejectsUnknownColumn() {
        let tables = [
            ImportedTable(
                name: "departments",
                columns: [CSVColumn(name: "id", inferredType: .integer)],
                rows: []
            ),
            ImportedTable(
                name: "employees",
                columns: [CSVColumn(name: "dept_id", inferredType: .integer)],
                rows: []
            )
        ]
        let viewModel = RelationshipViewModel()

        XCTAssertFalse(
            viewModel.addRelationship(
                sourceTableName: "departments",
                sourceColumnName: "missing",
                targetTableName: "employees",
                targetColumnName: "dept_id",
                type: .oneToMany,
                tables: tables
            )
        )
        XCTAssertEqual(viewModel.relationships.count, 0)
        XCTAssertEqual(viewModel.errorMessage, "关系中的字段必须来自所选数据表。")
    }

    func testCSVImporterAcceptsWindowsCRLFLineEndings() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sqlvl-crlf-\(UUID().uuidString).csv")
        let csv = "name,active\r\nAda,true\r\nGrace,false\r\n"
        try Data(csv.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let table = try CSVImporter().importTable(from: url)

        XCTAssertEqual(table.columns.map(\.name), ["name", "active"])
        XCTAssertEqual(table.rows, [["Ada", "true"], ["Grace", "false"]])
    }

    func testSQLFileImporterReadsUTF8SQL() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sqlvl-query-\(UUID().uuidString).sql")
        let sql = "SELECT name FROM employees WHERE active = true;"
        try Data(sql.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertEqual(try SQLFileImporter().readSQL(from: url), sql)
    }

    func testSQLFileImporterRejectsNonSQLExtension() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sqlvl-query-\(UUID().uuidString).txt")
        try Data("SELECT 1".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try SQLFileImporter().readSQL(from: url)) { error in
            XCTAssertEqual(error as? SQLFileImportError, .unsupportedExtension)
        }
    }

    func testSQLFileImporterRejectsInvalidUTF8() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sqlvl-query-\(UUID().uuidString).sql")
        try Data([0xFF, 0xFE, 0xFD]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try SQLFileImporter().readSQL(from: url)) { error in
            XCTAssertEqual(error as? SQLFileImportError, .invalidUTF8)
        }
    }

    @MainActor
    func testQueryViewModelImportsSQLText() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sqlvl-query-\(UUID().uuidString).sql")
        let sql = "SELECT 1"
        try Data(sql.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let viewModel = QueryViewModel()
        viewModel.importSQL(from: url)

        XCTAssertEqual(viewModel.sqlText, sql)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testProjectRepositoryRoundTripsTablesRelationshipsAndSelection() throws {
        let departments = ImportedTable(
            name: "departments",
            columns: [CSVColumn(name: "id", inferredType: .integer)],
            rows: [["10"]]
        )
        let employees = ImportedTable(
            name: "employees",
            columns: [CSVColumn(name: "dept_id", inferredType: .integer)],
            rows: [["10"]]
        )
        let relationship = TableRelationship(
            sourceTableName: "departments",
            sourceColumnName: "id",
            targetTableName: "employees",
            targetColumnName: "dept_id",
            type: .oneToMany
        )
        let document = ProjectDocument(
            tables: [departments, employees],
            relationships: [relationship],
            selectedTableName: "employees"
        )

        let repository = ProjectRepository()
        let restored = try repository.decode(repository.encode(document))

        XCTAssertEqual(restored, document)
        XCTAssertEqual(restored.tables.map(\.name), ["departments", "employees"])
        XCTAssertEqual(restored.relationships.first?.type, .oneToMany)
        XCTAssertEqual(restored.selectedTableName, "employees")
    }

    func testProjectRepositoryRejectsMalformedJSON() {
        XCTAssertThrowsError(try ProjectRepository().decode(Data("{\"schemaVersion\":1}".utf8))) { error in
            XCTAssertEqual(error as? ProjectRepositoryError, .decodingFailed)
        }
    }

    func testProjectRepositoryRejectsRelationshipReferencingMissingColumn() throws {
        let table = ImportedTable(
            name: "employees",
            columns: [CSVColumn(name: "id", inferredType: .integer)],
            rows: []
        )
        let invalidDocument = ProjectDocument(
            tables: [table],
            relationships: [
                TableRelationship(
                    sourceTableName: "employees",
                    sourceColumnName: "missing",
                    targetTableName: "employees",
                    targetColumnName: "id",
                    type: .oneToOne
                )
            ],
            selectedTableName: "employees"
        )

        XCTAssertThrowsError(try ProjectRepository().decode(try ProjectRepository().encode(invalidDocument))) { error in
            guard case let ProjectRepositoryError.invalidDocument(reason) = error else {
                return XCTFail("Expected invalid document error")
            }
            XCTAssertTrue(reason.contains("字段"))
        }
    }

    @MainActor
    func testRestoredQueryViewModelLoadsAllTablesForJoin() {
        let departments = ImportedTable(
            name: "departments",
            columns: [
                CSVColumn(name: "id", inferredType: .integer),
                CSVColumn(name: "name", inferredType: .text)
            ],
            rows: [["10", "技术部"]]
        )
        let employees = ImportedTable(
            name: "employees",
            columns: [
                CSVColumn(name: "name", inferredType: .text),
                CSVColumn(name: "dept_id", inferredType: .integer)
            ],
            rows: [["张三", "10"]]
        )
        let viewModel = QueryViewModel()

        XCTAssertTrue(viewModel.restore(tables: [departments, employees], selectedTableName: "employees"))
        viewModel.sqlText = """
        SELECT d.name, e.name
        FROM departments d
        INNER JOIN employees e ON d.id = e.dept_id
        """
        viewModel.execute()

        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.result?.rows, [["技术部", "张三"]])
    }

    func testParserIgnoresLineAndBlockCommentsAndHandlesEscapedQuotes() {
        let sql = """
        -- DELETE FROM employees;
        /* multi-line
           DROP TABLE employees; */
        SELECT 'it''s; DELETE' AS note FROM `employees`;
        """
        let result = ConservativeSQLParserService().parse(sql, dialect: .mysql)

        XCTAssertEqual(result.status, .supported)
        XCTAssertEqual(result.statementKind, .select)
    }

    func testParserRejectsUnclosedBlockComment() {
        let result = ConservativeSQLParserService().parse(
            "/* unclosed comment SELECT 1",
            dialect: .postgresql
        )

        XCTAssertEqual(result.status, .unsupported(reason: "块注释未闭合。"))
    }

    // MARK: - Teaching Engine Tests (06_TEST_STRATEGY.md)

    private func makeTeachingFixtureTables() -> [ImportedTable] {
        let departments = ImportedTable(
            name: "departments",
            columns: [
                CSVColumn(name: "id", inferredType: .integer),
                CSVColumn(name: "name", inferredType: .text)
            ],
            rows: [
                ["10", "技术部"],
                ["20", "产品部"],
                ["40", "财务部"]
            ]
        )
        let employees = ImportedTable(
            name: "employees",
            columns: [
                CSVColumn(name: "id", inferredType: .integer),
                CSVColumn(name: "name", inferredType: .text),
                CSVColumn(name: "dept_id", inferredType: .integer),
                CSVColumn(name: "salary", inferredType: .integer)
            ],
            rows: [
                ["1", "张三", "10", "12000"],
                ["2", "李四", "20", "9000"],
                ["3", "王五", "10", "15000"],
                ["4", "赵六", "30", "6000"],
                ["5", "钱七", "", "8000"]
            ]
        )
        return [departments, employees]
    }

    func testTeachingEngineInnerJoinMatchesDuckDBAndTracksLineage() throws {
        let tables = makeTeachingFixtureTables()
        let sql = """
        SELECT d.name, e.name
        FROM departments d
        INNER JOIN employees e ON d.id = e.dept_id
        ORDER BY e.id ASC
        """
        let engine = try DuckDBEngine()
        for table in tables { try engine.load(table: table) }
        let actual = try engine.query(sql, dialect: .postgresql)

        let analysis = SQLTeachingEngine().analyze(
            sql: sql,
            dialect: .postgresql,
            tables: tables,
            actualResult: actual
        )

        XCTAssertEqual(analysis.plan.analysisStatus, .fullySupported)
        XCTAssertEqual(analysis.verificationStatus, .verifiedConsistent)
        XCTAssertEqual(analysis.simulatedResult?.columns, ["name", "name_1"])
        XCTAssertEqual(analysis.simulatedResult?.rows, [
            ["技术部", "张三"],
            ["产品部", "李四"],
            ["技术部", "王五"]
        ])
        XCTAssertNoThrow(try analysis.plan.validate())

        let joinStep = try XCTUnwrap(analysis.plan.steps.first { $0.operation == .innerJoin })
        XCTAssertEqual(joinStep.events.filter { $0.type == .joinMatch }.count, 3)
        XCTAssertEqual(joinStep.events.filter { $0.type == .joinNoMatch }.count, 1)

        let orderStep = try XCTUnwrap(analysis.plan.steps.first { $0.operation == .orderBy })
        XCTAssertTrue(orderStep.explanation?.contains("e.id") == true)
        XCTAssertTrue(orderStep.explanation?.contains("未包含在 SELECT 输出列中") == true)
    }

    func testTeachingEngineLeftJoinEmitsNullExtendedAndMatchesDuckDB() throws {
        let tables = makeTeachingFixtureTables()
        let sql = """
        SELECT d.name, e.name
        FROM departments d
        LEFT JOIN employees e ON d.id = e.dept_id
        ORDER BY d.id ASC, e.id ASC
        """
        let engine = try DuckDBEngine()
        for table in tables { try engine.load(table: table) }
        let actual = try engine.query(sql, dialect: .mysql)

        let analysis = SQLTeachingEngine().analyze(
            sql: sql,
            dialect: .mysql,
            tables: tables,
            actualResult: actual
        )

        XCTAssertEqual(analysis.plan.analysisStatus, .fullySupported)
        XCTAssertEqual(analysis.verificationStatus, .verifiedConsistent)
        XCTAssertEqual(analysis.simulatedResult?.rows, [
            ["技术部", "张三"],
            ["技术部", "王五"],
            ["产品部", "李四"],
            ["财务部", nil]
        ])

        let joinStep = try XCTUnwrap(analysis.plan.steps.first { $0.operation == .leftJoin })
        XCTAssertEqual(joinStep.events.filter { $0.type == .nullExtended }.count, 1)
    }

    func testTeachingEngineLeftJoinThenWhereFiltersNullExtendedRow() throws {
        let tables = makeTeachingFixtureTables()
        let sql = """
        SELECT d.name, e.name
        FROM departments d
        LEFT JOIN employees e ON d.id = e.dept_id
        WHERE e.salary > 10000
        """
        let engine = try DuckDBEngine()
        for table in tables { try engine.load(table: table) }
        let actual = try engine.query(sql)

        let analysis = SQLTeachingEngine().analyze(
            sql: sql,
            dialect: .auto,
            tables: tables,
            actualResult: actual
        )

        XCTAssertEqual(analysis.plan.analysisStatus, .fullySupported)
        XCTAssertEqual(analysis.verificationStatus, .verifiedConsistent)

        let joinStep = try XCTUnwrap(analysis.plan.steps.first { $0.operation == .leftJoin })
        let joinOut = try XCTUnwrap(analysis.relationsByID[joinStep.outputRelationID ?? ""])
        XCTAssertEqual(joinOut.rows.count, 4) // Includes 财务部 + NULL before WHERE

        let whereStep = try XCTUnwrap(analysis.plan.steps.first { $0.operation == .where })
        let whereOut = try XCTUnwrap(analysis.relationsByID[whereStep.outputRelationID ?? ""])
        XCTAssertEqual(whereOut.rows.count, 2) // 财务部 + 李四 filtered out
    }

    func testTeachingEngineHonestyDegradesForUnionAndDetectsMismatch() {
        let tables = makeTeachingFixtureTables()
        let unionAnalysis = SQLTeachingEngine().analyze(
            sql: "SELECT id FROM departments UNION SELECT id FROM employees",
            dialect: .postgresql,
            tables: tables,
            actualResult: nil
        )
        XCTAssertEqual(unionAnalysis.plan.analysisStatus, .partial)
        XCTAssertNil(unionAnalysis.simulatedResult)

        let mismatchStatus = SQLTeachingEngine.verify(
            simulated: QueryResult(columns: ["name"], rows: [["技术部"]]),
            against: QueryResult(columns: ["name"], rows: [["产品部"]]),
            ordered: false
        )
        if case .mismatch = mismatchStatus {
            // Expected
        } else {
            XCTFail("Expected mismatch status")
        }
    }

    @MainActor
    func testTeachingPlayerViewModelStepsForwardBackwardAndHighlightsSQL() {
        let tables = makeTeachingFixtureTables()
        let queryViewModel = QueryViewModel()
        XCTAssertTrue(queryViewModel.restore(tables: tables, selectedTableName: "departments"))
        queryViewModel.sqlText = """
        SELECT d.name, e.name
        FROM departments d
        INNER JOIN employees e ON d.id = e.dept_id
        WHERE e.salary > 10000
        """
        queryViewModel.execute()

        let analysis = queryViewModel.teachingAnalysis
        XCTAssertNotNil(analysis)
        XCTAssertEqual(analysis?.verificationStatus, .verifiedConsistent)

        let player = TeachingPlayerViewModel()
        player.load(analysis)
        XCTAssertEqual(player.currentStep?.operation, .from)
        XCTAssertFalse(player.canGoPrevious)
        XCTAssertTrue(player.canGoNext)

        player.nextStep()
        XCTAssertEqual(player.currentStep?.operation, .innerJoin)
        XCTAssertTrue(player.canGoPrevious)
        XCTAssertEqual(player.inputSnapshots.count, 2)
        XCTAssertNotNil(player.outputSnapshot)

        player.nextStep()
        XCTAssertEqual(player.currentStep?.operation, .where)
        XCTAssertEqual(player.highlightedSQLSnippet(in: queryViewModel.sqlText), "WHERE e.salary > 10000")

        player.previousStep()
        XCTAssertEqual(player.currentStep?.operation, .innerJoin)

        player.reset()
        XCTAssertEqual(player.currentStepIndex, 0)
    }

    func testTeachingEngineGroupByHavingMatchesDuckDBCaseD() throws {
        let tables = makeTeachingFixtureTables()
        let sql = """
        SELECT dept_id, COUNT(*) AS employee_count
        FROM employees
        WHERE salary > 5000
        GROUP BY dept_id
        HAVING COUNT(*) > 1
        """
        let engine = try DuckDBEngine()
        for table in tables { try engine.load(table: table) }
        let actual = try engine.query(sql, dialect: .postgresql)

        let analysis = SQLTeachingEngine().analyze(
            sql: sql,
            dialect: .postgresql,
            tables: tables,
            actualResult: actual
        )

        XCTAssertEqual(analysis.plan.analysisStatus, .fullySupported)
        XCTAssertEqual(analysis.verificationStatus, .verifiedConsistent)
        XCTAssertEqual(analysis.simulatedResult?.columns, ["dept_id", "employee_count"])
        XCTAssertEqual(analysis.simulatedResult?.rows, [["10", "2"]])

        let groupStep = try XCTUnwrap(analysis.plan.steps.first { $0.operation == .groupBy })
        let groupOut = try XCTUnwrap(analysis.relationsByID[groupStep.outputRelationID ?? ""])
        XCTAssertEqual(groupOut.rows.count, 4) // 10, 20, 30, NULL

        let havingStep = try XCTUnwrap(analysis.plan.steps.first { $0.operation == .having })
        XCTAssertEqual(havingStep.events.filter { $0.type == .groupFiltered }.count, 3)
    }

    func testTeachingEngineAggregatesSumAvgMinMaxMatchDuckDB() throws {
        let tables = makeTeachingFixtureTables()
        let sql = """
        SELECT dept_id, SUM(salary) AS total_salary, AVG(salary) AS avg_salary, MIN(salary) AS min_salary, MAX(salary) AS max_salary
        FROM employees
        GROUP BY dept_id
        ORDER BY dept_id ASC
        """
        let engine = try DuckDBEngine()
        for table in tables { try engine.load(table: table) }
        let actual = try engine.query(sql, dialect: .mysql)

        let analysis = SQLTeachingEngine().analyze(
            sql: sql,
            dialect: .mysql,
            tables: tables,
            actualResult: actual
        )

        XCTAssertEqual(analysis.plan.analysisStatus, .fullySupported)
        XCTAssertEqual(analysis.verificationStatus, .verifiedConsistent)
    }

    @MainActor
    func testSampleDatasetPackLoadsAndAllPresetsVerifyAgainstDuckDB() {
        let pack = SampleDatasetPack.companyStarter
        let queryViewModel = QueryViewModel()
        XCTAssertTrue(queryViewModel.restore(tables: pack.tables, selectedTableName: pack.defaultSelectedTable))

        for sql in [pack.starterSQL] + pack.presets.map(\.sql) {
            queryViewModel.sqlText = sql
            queryViewModel.execute()
            XCTAssertNil(queryViewModel.errorMessage, "Preset failed: \(sql)")
            XCTAssertNotNil(queryViewModel.result)
            XCTAssertEqual(queryViewModel.teachingAnalysis?.plan.analysisStatus, .fullySupported)
            XCTAssertEqual(queryViewModel.teachingAnalysis?.verificationStatus, .verifiedConsistent)
        }
    }

    func testTeachingEngineNonRecursiveCTEAndDistinctMatchDuckDB() throws {
        let tables = makeTeachingFixtureTables()
        let sql = """
        WITH high_earners AS (
            SELECT dept_id, salary
            FROM employees
            WHERE salary >= 9000
        )
        SELECT DISTINCT d.name
        FROM high_earners h
        INNER JOIN departments d ON h.dept_id = d.id
        ORDER BY d.name ASC
        """
        let engine = try DuckDBEngine()
        for table in tables { try engine.load(table: table) }
        let actual = try engine.query(sql, dialect: .postgresql)

        let analysis = SQLTeachingEngine().analyze(
            sql: sql,
            dialect: .postgresql,
            tables: tables,
            actualResult: actual
        )

        XCTAssertEqual(analysis.plan.analysisStatus, .fullySupported)
        XCTAssertEqual(analysis.verificationStatus, .verifiedConsistent)
        XCTAssertNoThrow(try analysis.plan.validate())
        XCTAssertEqual(analysis.simulatedResult?.rows, [["产品部"], ["技术部"]])
        XCTAssertTrue(analysis.plan.steps.contains { $0.operation == .cte })
        XCTAssertTrue(analysis.plan.steps.contains { $0.operation == .distinct })
    }

    func testTeachingEngineRecursiveCTEHonestyDegrades() {
        let tables = makeTeachingFixtureTables()
        let sql = "WITH RECURSIVE nums AS (SELECT id FROM departments) SELECT * FROM nums"
        let analysis = SQLTeachingEngine().analyze(
            sql: sql,
            dialect: .postgresql,
            tables: tables,
            actualResult: nil
        )

        XCTAssertEqual(analysis.plan.analysisStatus, .partial)
        XCTAssertNil(analysis.simulatedResult)
    }

    @MainActor
    func testDDLImporterParsesTablesTypesAndForeignKeyRelationships() throws {
        let ddl = """
        -- MySQL & PostgreSQL mixed DDL
        CREATE TABLE IF NOT EXISTS `departments` (
            `id` BIGINT PRIMARY KEY,
            `name` VARCHAR(64) NOT NULL
        ) ENGINE=InnoDB;

        CREATE TABLE employees (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            dept_id INT,
            salary DECIMAL(10, 2),
            active BOOLEAN,
            FOREIGN KEY (dept_id) REFERENCES departments(id)
        );
        """

        let parsed = try DDLImporter().parse(ddl)
        XCTAssertEqual(parsed.tables.map(\.name), ["departments", "employees"])
        XCTAssertEqual(parsed.tables[1].columns.map(\.inferredType), [.integer, .text, .integer, .decimal, .boolean])
        XCTAssertEqual(parsed.suggestedRelationships.count, 1)
        XCTAssertEqual(parsed.suggestedRelationships[0].sourceTableName, "departments")
        XCTAssertEqual(parsed.suggestedRelationships[0].targetTableName, "employees")

        let csvVM = CSVImportViewModel()
        let relVM = RelationshipViewModel()
        let imported = csvVM.importDDL(ddl, relationshipViewModel: relVM)
        XCTAssertEqual(imported.count, 2)
        XCTAssertEqual(relVM.relationships.count, 1)
    }

    @MainActor
    func testAIAssistantEnforcesSchemaOnlyAndSafetyValidation() async {
        final class InMemoryKeyStore: APIKeyStore, @unchecked Sendable {
            var keys: [String: String] = ["openAI": "test-key", "default": "test-key"]
            func saveAPIKey(_ key: String, for account: String) throws { keys[account] = key }
            func loadAPIKey(for account: String) -> String? { keys[account] }
            func deleteAPIKey(for account: String) throws { keys.removeValue(forKey: account) }
        }

        struct MockAIService: AIService {
            let nextSQL: String
            func generateSQL(question: String, schema: AISchemaContext, dialect: SQLDialect, config: AIProviderConfiguration) async throws -> String {
                nextSQL
            }
            func explainSQL(_ sql: String, schema: AISchemaContext, dialect: SQLDialect, config: AIProviderConfiguration) async throws -> String {
                "测试解释：\(sql)"
            }
        }

        let tables = makeTeachingFixtureTables()
        let schema = AISchemaContext.from(tables: tables, relationships: [])
        let promptText = schema.formattedPromptDescription()
        XCTAssertFalse(promptText.contains("张三"))
        XCTAssertFalse(promptText.contains("12000"))

        let unsafeVM = AIAssistantViewModel(
            aiService: MockAIService(nextSQL: "DROP TABLE employees;"),
            keyStore: InMemoryKeyStore()
        )
        unsafeVM.questionText = "删除员工表"
        await unsafeVM.generateSQL(tables: tables, relationships: [], dialect: .mysql)
        XCTAssertFalse(unsafeVM.isGeneratedSQLSafe)
        XCTAssertNotNil(unsafeVM.safetyWarning)

        let safeVM = AIAssistantViewModel(
            aiService: MockAIService(nextSQL: "SELECT name FROM employees WHERE salary > 10000"),
            keyStore: InMemoryKeyStore()
        )
        safeVM.questionText = "查询高薪员工"
        await safeVM.generateSQL(tables: tables, relationships: [], dialect: .postgresql)
        XCTAssertTrue(safeVM.isGeneratedSQLSafe)
        XCTAssertNil(safeVM.safetyWarning)
        XCTAssertEqual(safeVM.generatedSQL, "SELECT name FROM employees WHERE salary > 10000")
    }

    @MainActor
    func testQueryViewModelRecordsAndRestoresHistory() {
        let pack = SampleDatasetPack.companyStarter
        let vm = QueryViewModel()
        XCTAssertTrue(vm.restore(tables: pack.tables, selectedTableName: "departments"))

        vm.sqlText = "SELECT name FROM departments ORDER BY id"
        vm.selectedDialect = .mysql
        vm.execute()
        XCTAssertEqual(vm.history.count, 1)
        XCTAssertTrue(vm.history[0].succeeded)
        XCTAssertEqual(vm.history[0].rowCount, 3)

        vm.sqlText = "DELETE FROM departments"
        vm.selectedDialect = .postgresql
        vm.execute()
        XCTAssertEqual(vm.history.count, 2)
        XCTAssertFalse(vm.history[0].succeeded)

        vm.applyHistoryEntry(vm.history[1])
        XCTAssertEqual(vm.sqlText, "SELECT name FROM departments ORDER BY id")
        XCTAssertEqual(vm.selectedDialect, .mysql)

        vm.clearHistory()
        XCTAssertTrue(vm.history.isEmpty)
    }

    func testAIWireFormatsBuildRequestsAndParseResponses() throws {
        // 1. OpenAI Responses API (/v1/responses)
        let openAIConfig = AIProviderConfiguration(
            endpointURL: URL(string: AIProviderPreset.openAI.defaultEndpoint)!,
            model: AIProviderPreset.openAI.defaultModel,
            apiKey: "sk-test",
            wireFormat: .openAIResponses
        )
        let openAIReq = try OpenAICompatibleAIService.buildURLRequest(system: "sys", user: "usr", config: openAIConfig)
        let openAIBody = try JSONSerialization.jsonObject(with: openAIReq.httpBody!) as! [String: Any]
        XCTAssertEqual(openAIBody["instructions"] as? String, "sys")
        XCTAssertEqual(openAIBody["input"] as? String, "usr")
        let openAIRespData = Data(#"{"output":[{"type":"message","content":[{"type":"output_text","text":"SELECT 1"}]}]}"#.utf8)
        XCTAssertEqual(try OpenAICompatibleAIService.extractText(from: openAIRespData, wireFormat: .openAIResponses), "SELECT 1")

        // 2. DeepSeek / Chat Completions API
        let deepSeekConfig = AIProviderConfiguration(
            endpointURL: URL(string: AIProviderPreset.deepSeek.defaultEndpoint)!,
            model: AIProviderPreset.deepSeek.defaultModel,
            apiKey: "ds-test",
            wireFormat: .chatCompletions
        )
        let dsReq = try OpenAICompatibleAIService.buildURLRequest(system: "sys", user: "usr", config: deepSeekConfig)
        let dsBody = try JSONSerialization.jsonObject(with: dsReq.httpBody!) as! [String: Any]
        XCTAssertNotNil(dsBody["messages"])
        let dsRespData = Data(#"{"choices":[{"message":{"content":"SELECT 2"}}]}"#.utf8)
        XCTAssertEqual(try OpenAICompatibleAIService.extractText(from: dsRespData, wireFormat: .chatCompletions), "SELECT 2")

        // 3. Anthropic Messages API
        let anthropicConfig = AIProviderConfiguration(
            endpointURL: URL(string: AIProviderPreset.anthropic.defaultEndpoint)!,
            model: AIProviderPreset.anthropic.defaultModel,
            apiKey: "ant-test",
            wireFormat: .anthropicMessages
        )
        let antReq = try OpenAICompatibleAIService.buildURLRequest(system: "sys", user: "usr", config: anthropicConfig)
        XCTAssertEqual(antReq.value(forHTTPHeaderField: "x-api-key"), "ant-test")
        XCTAssertEqual(antReq.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        let antRespData = Data(#"{"content":[{"type":"text","text":"SELECT 3"}]}"#.utf8)
        XCTAssertEqual(try OpenAICompatibleAIService.extractText(from: antRespData, wireFormat: .anthropicMessages), "SELECT 3")
    }

    @MainActor
    func testCustomAIEndpointProfileLifecycleAndKeychainIsolation() {
        final class InMemoryKeyStore: APIKeyStore, @unchecked Sendable {
            var keys: [String: String] = [:]
            func saveAPIKey(_ key: String, for account: String) throws { keys[account] = key }
            func loadAPIKey(for account: String) -> String? { keys[account] }
            func deleteAPIKey(for account: String) throws { keys.removeValue(forKey: account) }
        }

        let keyStore = InMemoryKeyStore()
        let vm = AIAssistantViewModel(keyStore: keyStore)
        let added = vm.addCustomProfile(
            name: "本地 Ollama",
            endpointURL: "http://localhost:11434/v1/chat/completions",
            model: "qwen2.5-coder",
            wireFormat: .chatCompletions
        )
        XCTAssertNotNil(added)
        XCTAssertEqual(vm.selectedPreset, .custom)
        XCTAssertEqual(vm.selectedCustomProfileID, added?.id)
        XCTAssertFalse(vm.hasSavedAPIKey)

        vm.apiKeyInput = "ollama-local-key"
        vm.saveAPIKey()
        XCTAssertTrue(vm.hasSavedAPIKey)
        if let profile = added {
            XCTAssertEqual(keyStore.keys[profile.keychainAccount], "ollama-local-key")
            vm.deleteCustomProfile(id: profile.id)
            XCTAssertNil(keyStore.keys[profile.keychainAccount])
        }
    }

    @MainActor
    func testCustomPromptTemplatesSaveResetAndFlowToAIService() async {
        final class InMemoryKeyStore: APIKeyStore, @unchecked Sendable {
            func saveAPIKey(_ key: String, for account: String) throws {}
            func loadAPIKey(for account: String) -> String? { "test-key" }
            func deleteAPIKey(for account: String) throws {}
        }

        final class CapturingAIService: AIService, @unchecked Sendable {
            var lastExplainPrompt: String?
            func generateSQL(question: String, schema: AISchemaContext, dialect: SQLDialect, config: AIProviderConfiguration) async throws -> String {
                "SELECT 1"
            }
            func explainSQL(_ sql: String, schema: AISchemaContext, dialect: SQLDialect, config: AIProviderConfiguration) async throws -> String {
                lastExplainPrompt = config.explainSystemPrompt
                return "ok"
            }
        }

        let capturing = CapturingAIService()
        let vm = AIAssistantViewModel(aiService: capturing, keyStore: InMemoryKeyStore())
        vm.explainPromptTemplate = "用一句话总结这条 SQL 的作用。"
        vm.savePromptTemplates()
        await vm.explainSQL("SELECT * FROM departments", tables: makeTeachingFixtureTables(), relationships: [], dialect: .mysql)
        XCTAssertEqual(capturing.lastExplainPrompt, "用一句话总结这条 SQL 的作用。")

        vm.resetPromptTemplates()
        XCTAssertEqual(vm.explainPromptTemplate, AIServiceDefaults.explainSystemPrompt)
    }

    // MARK: - SwiftSQLParserService AST Tests

    func testSwiftSQLParserExtractsASTSummaryForJoinAndAggregates() {
        let sql = """
        -- 统计部门平均薪资
        SELECT DISTINCT d.name, AVG(e.salary) AS avg_salary
        FROM departments d
        INNER JOIN employees e ON d.id = e.dept_id
        GROUP BY d.name
        HAVING AVG(e.salary) > 10000
        ORDER BY avg_salary DESC
        LIMIT 5;
        """
        let result = SwiftSQLParserService().parse(sql, dialect: .postgresql)

        XCTAssertEqual(result.status, .supported)
        XCTAssertEqual(result.statementKind, .select)
        XCTAssertEqual(result.astSummary?.referencedTables, ["departments", "employees"])
        XCTAssertEqual(result.astSummary?.hasDistinct, true)
        XCTAssertEqual(result.astSummary?.hasGroupBy, true)
        XCTAssertEqual(result.astSummary?.hasHaving, true)
        XCTAssertEqual(result.astSummary?.hasOrderBy, true)
        XCTAssertEqual(result.astSummary?.hasLimit, true)
        XCTAssertEqual(result.astSummary?.hasSubquery, false)
        XCTAssertEqual(result.astSummary?.hasSetOperation, false)
    }

    func testSwiftSQLParserExtractsCTENamesAndSubqueryAndWindowFlags() {
        let sql = """
        WITH dept_emp AS (
            SELECT id, dept_id, salary,
                   ROW_NUMBER() OVER (PARTITION BY dept_id ORDER BY salary DESC) AS rn
            FROM employees
        )
        SELECT name FROM dept_emp
        WHERE EXISTS (SELECT 1 FROM departments d WHERE d.id = dept_emp.dept_id);
        """
        let result = SwiftSQLParserService().parse(sql, dialect: .mysql)

        XCTAssertEqual(result.status, .supported)
        XCTAssertEqual(result.statementKind, .with)
        XCTAssertEqual(result.astSummary?.cteNames, ["dept_emp"])
        XCTAssertEqual(result.astSummary?.hasWindowFunction, true)
        XCTAssertEqual(result.astSummary?.hasSubquery, true)
        XCTAssertTrue(result.astSummary?.referencedTables.contains("employees") == true)
        XCTAssertTrue(result.astSummary?.referencedTables.contains("departments") == true)
    }

    func testSwiftSQLParserDetectsSetOperationAndRejectsDMLDDLAndMultiStatements() {
        let parser = SwiftSQLParserService()

        let unionResult = parser.parse("SELECT id FROM departments UNION SELECT id FROM employees", dialect: .auto)
        XCTAssertEqual(unionResult.status, .supported)
        XCTAssertEqual(unionResult.astSummary?.hasSetOperation, true)

        let quotedResult = parser.parse("SELECT 'DROP TABLE employees; DELETE' AS msg FROM departments", dialect: .mysql)
        XCTAssertEqual(quotedResult.status, .supported)

        for blocked in [
            "DELETE FROM employees",
            "DROP TABLE departments",
            "CREATE TABLE t (id INT)",
            "COPY employees TO '/tmp/out.csv'",
            "SELECT 1; SELECT 2",
            "/* unclosed"
        ] {
            let res = parser.parse(blocked, dialect: .auto)
            guard case .unsupported = res.status else {
                XCTFail("Expected unsupported for: \(blocked)")
                continue
            }
        }
    }

    // MARK: - Subquery Simulation Tests (IN / NOT IN / EXISTS / NOT EXISTS)

    func testTeachingEngineInListAndNotInListMatchDuckDB() throws {
        let tables = makeTeachingFixtureTables()
        let duck = try DuckDBEngine()
        for table in tables { try duck.load(table: table) }

        let sql = """
        SELECT id, name
        FROM employees
        WHERE dept_id IN (10, 20) AND id NOT IN (2)
        ORDER BY id;
        """
        let actual = try duck.query(sql)
        let analysis = SQLTeachingEngine().analyze(sql: sql, dialect: .postgresql, tables: tables, actualResult: actual)

        XCTAssertEqual(analysis.plan.analysisStatus, .fullySupported)
        XCTAssertEqual(analysis.verificationStatus, .verifiedConsistent)
        XCTAssertEqual(analysis.simulatedResult?.rows, [["1", "张三"], ["3", "王五"]])
    }

    func testTeachingEngineInSubqueryAndNotInWithNullMatchDuckDB() throws {
        let tables = makeTeachingFixtureTables()
        let duck = try DuckDBEngine()
        for table in tables { try duck.load(table: table) }

        let inSQL = """
        SELECT name
        FROM employees
        WHERE dept_id IN (SELECT id FROM departments)
        ORDER BY id;
        """
        let inActual = try duck.query(inSQL)
        let inAnalysis = SQLTeachingEngine().analyze(sql: inSQL, dialect: .mysql, tables: tables, actualResult: inActual)

        XCTAssertEqual(inAnalysis.plan.analysisStatus, .fullySupported)
        XCTAssertEqual(inAnalysis.verificationStatus, .verifiedConsistent)
        XCTAssertEqual(inAnalysis.simulatedResult?.rows, [["张三"], ["李四"], ["王五"]])

        // Classic SQL NULL trap: employees.dept_id contains NULL (钱七), so NOT IN returns 0 rows
        let notInNullSQL = """
        SELECT name
        FROM departments
        WHERE id NOT IN (SELECT dept_id FROM employees);
        """
        let notInActual = try duck.query(notInNullSQL)
        let notInAnalysis = SQLTeachingEngine().analyze(sql: notInNullSQL, dialect: .postgresql, tables: tables, actualResult: notInActual)

        XCTAssertEqual(notInAnalysis.plan.analysisStatus, .fullySupported)
        XCTAssertEqual(notInAnalysis.verificationStatus, .verifiedConsistent)
        XCTAssertEqual(notInAnalysis.simulatedResult?.rows, [])
    }

    func testTeachingEngineCorrelatedExistsAndNotExistsMatchDuckDB() throws {
        let tables = makeTeachingFixtureTables()
        let duck = try DuckDBEngine()
        for table in tables { try duck.load(table: table) }

        let existsSQL = """
        SELECT d.name
        FROM departments d
        WHERE EXISTS (
            SELECT 1 FROM employees e WHERE e.dept_id = d.id
        )
        ORDER BY d.id;
        """
        let existsActual = try duck.query(existsSQL)
        let existsAnalysis = SQLTeachingEngine().analyze(sql: existsSQL, dialect: .postgresql, tables: tables, actualResult: existsActual)

        XCTAssertEqual(existsAnalysis.plan.analysisStatus, .fullySupported)
        XCTAssertEqual(existsAnalysis.verificationStatus, .verifiedConsistent)
        XCTAssertEqual(existsAnalysis.simulatedResult?.rows, [["技术部"], ["产品部"]])

        let notExistsSQL = """
        SELECT d.name
        FROM departments d
        WHERE NOT EXISTS (
            SELECT 1 FROM employees e WHERE e.dept_id = d.id
        )
        ORDER BY d.id;
        """
        let notExistsActual = try duck.query(notExistsSQL)
        let notExistsAnalysis = SQLTeachingEngine().analyze(sql: notExistsSQL, dialect: .mysql, tables: tables, actualResult: notExistsActual)

        XCTAssertEqual(notExistsAnalysis.plan.analysisStatus, .fullySupported)
        XCTAssertEqual(notExistsAnalysis.verificationStatus, .verifiedConsistent)
        XCTAssertEqual(notExistsAnalysis.simulatedResult?.rows, [["财务部"]])
    }

    @MainActor
    func testTeachingPlayerViewModelTracesAndHighlightsResultRowLineage() throws {
        let tables = makeTeachingFixtureTables()
        let duck = try DuckDBEngine()
        for table in tables { try duck.load(table: table) }

        let sql = """
        SELECT d.name AS dept, e.name AS emp
        FROM departments d
        INNER JOIN employees e ON d.id = e.dept_id
        ORDER BY e.id;
        """
        let actual = try duck.query(sql)
        let analysis = SQLTeachingEngine().analyze(sql: sql, dialect: .postgresql, tables: tables, actualResult: actual)

        let player = TeachingPlayerViewModel()
        player.load(analysis)
        XCTAssertFalse(player.hasActiveLineageSelection)

        // Select first result row: ["技术部", "张三"]
        player.selectResultRowForLineage(at: 0, matchingValues: ["技术部", "张三"])
        XCTAssertTrue(player.hasActiveLineageSelection)
        XCTAssertEqual(player.selectedResultRowIndex, 0)
        XCTAssertEqual(player.selectedLineageSourceRowIDs, ["departments:1", "employees:1"])
        XCTAssertNotNil(player.lineageSummaryText)

        // Verify lineage highlights in the INNER JOIN step's input snapshots
        guard let joinIndex = player.steps.firstIndex(where: { $0.operation == .innerJoin }) else {
            return XCTFail("Missing INNER_JOIN step")
        }
        player.selectStep(at: joinIndex)
        let leftInput = try XCTUnwrap(player.inputSnapshots.first)
        let rightInput = try XCTUnwrap(player.inputSnapshots.last)

        XCTAssertEqual(leftInput.rows.filter { player.isLineageHighlighted($0) }.map(\.id), ["departments:1"])
        XCTAssertEqual(rightInput.rows.filter { player.isLineageHighlighted($0) }.map(\.id), ["employees:1"])

        // Toggle off by selecting same result row again
        player.selectResultRowForLineage(at: 0, matchingValues: ["技术部", "张三"])
        XCTAssertFalse(player.hasActiveLineageSelection)
        XCTAssertNil(player.selectedResultRowIndex)
    }

    // MARK: - SQL Comparison Mode Tests

    @MainActor
    func testSQLComparisonViewModelComparesInnerVsLeftJoinAndFindsDiffRows() throws {
        let tables = makeTeachingFixtureTables()
        let vm = SQLComparisonViewModel()
        vm.applyPreset(SQLComparisonViewModel.builtInPresets[0]) // INNER JOIN vs LEFT JOIN
        vm.runComparison(tables: tables)

        let report = try XCTUnwrap(vm.report)
        XCTAssertTrue(report.left.isSuccess)
        XCTAssertTrue(report.right.isSuccess)

        let diff = try XCTUnwrap(report.rowDiff)
        XCTAssertTrue(diff.columnsEqual)
        XCTAssertEqual(diff.leftRowCount, 3)
        XCTAssertEqual(diff.rightRowCount, 5)
        XCTAssertEqual(diff.commonRowCount, 3)
        XCTAssertEqual(diff.onlyInLeftRows, [])
        XCTAssertEqual(diff.onlyInRightRows, [[nil, "赵六"], [nil, "钱七"]])
        XCTAssertFalse(diff.areResultsIdentical)
        XCTAssertFalse(report.stepSummaries.isEmpty)
    }

    @MainActor
    func testSQLComparisonViewModelBlocksUnsafeSQL() throws {
        let tables = makeTeachingFixtureTables()
        let vm = SQLComparisonViewModel(
            leftSQL: "SELECT id FROM departments",
            rightSQL: "DELETE FROM departments"
        )
        vm.runComparison(tables: tables)

        let report = try XCTUnwrap(vm.report)
        XCTAssertTrue(report.left.isSuccess)
        XCTAssertFalse(report.right.isSuccess)
        XCTAssertNotNil(report.right.errorMessage)
        XCTAssertNil(report.rowDiff)
    }
}
