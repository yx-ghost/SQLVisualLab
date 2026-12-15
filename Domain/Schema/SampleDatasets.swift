import Foundation

struct SampleSQLPreset: Identifiable, Sendable {
    let id: String
    let title: String
    let sql: String
}

struct SampleDatasetPack: Sendable {
    let tables: [ImportedTable]
    let relationships: [TableRelationship]
    let defaultSelectedTable: String
    let starterSQL: String
    let presets: [SampleSQLPreset]

    static let companyStarter = SampleDatasetPack(
        tables: [
            ImportedTable(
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
            ),
            ImportedTable(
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
            ),
            ImportedTable(
                name: "projects",
                columns: [
                    CSVColumn(name: "id", inferredType: .integer),
                    CSVColumn(name: "title", inferredType: .text),
                    CSVColumn(name: "lead_emp_id", inferredType: .integer),
                    CSVColumn(name: "budget", inferredType: .integer)
                ],
                rows: [
                    ["101", "可视化引擎", "1", "300000"],
                    ["102", "移动工作台", "2", "180000"],
                    ["103", "数据安全审计", "3", "220000"],
                    ["104", "预算归档", "", "90000"]
                ]
            )
        ],
        relationships: [
            TableRelationship(
                sourceTableName: "departments",
                sourceColumnName: "id",
                targetTableName: "employees",
                targetColumnName: "dept_id",
                type: .oneToMany
            ),
            TableRelationship(
                sourceTableName: "employees",
                sourceColumnName: "id",
                targetTableName: "projects",
                targetColumnName: "lead_emp_id",
                type: .oneToMany
            )
        ],
        defaultSelectedTable: "departments",
        starterSQL: """
        SELECT d.name AS department, e.name AS employee, e.salary
        FROM departments d
        LEFT JOIN employees e ON d.id = e.dept_id
        ORDER BY d.id ASC, e.id ASC
        """,
        presets: [
            SampleSQLPreset(
                id: "inner_join",
                title: "INNER JOIN：仅保留匹配部门的员工",
                sql: """
                SELECT d.name AS department, e.name AS employee, e.salary
                FROM departments d
                INNER JOIN employees e ON d.id = e.dept_id
                ORDER BY e.id ASC
                """
            ),
            SampleSQLPreset(
                id: "left_join",
                title: "LEFT JOIN：保留全部部门（含无员工部门）",
                sql: """
                SELECT d.name AS department, e.name AS employee
                FROM departments d
                LEFT JOIN employees e ON d.id = e.dept_id
                ORDER BY d.id ASC, e.id ASC
                """
            ),
            SampleSQLPreset(
                id: "left_join_where",
                title: "LEFT JOIN + WHERE：体会 ON 与 WHERE 的区别",
                sql: """
                SELECT d.name AS department, e.name AS employee, e.salary
                FROM departments d
                LEFT JOIN employees e ON d.id = e.dept_id
                WHERE e.salary > 10000
                """
            ),
            SampleSQLPreset(
                id: "group_by_having",
                title: "GROUP BY + HAVING：按部门统计人数",
                sql: """
                SELECT dept_id, COUNT(*) AS employee_count, SUM(salary) AS total_salary
                FROM employees
                WHERE salary > 5000
                GROUP BY dept_id
                HAVING COUNT(*) > 1
                """
            ),
            SampleSQLPreset(
                id: "cte_high_earners",
                title: "WITH (CTE)：先筛选高薪员工再关联部门",
                sql: """
                WITH high_earners AS (
                    SELECT id, name, dept_id, salary
                    FROM employees
                    WHERE salary >= 10000
                )
                SELECT d.name AS department, h.name AS employee, h.salary
                FROM high_earners h
                INNER JOIN departments d ON h.dept_id = d.id
                ORDER BY h.salary DESC
                """
            )
        ]
    )
}
