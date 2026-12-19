# Project Brief: SQL Server DWH DataOps Demonstrator

## 1. Project objective

Build a complete, working demonstration of modern DataOps practices for a Microsoft SQL Server data warehouse.

The project must demonstrate how a database development team can use Git, SQL Database Projects, automated testing, CI/CD and AI coding agents to manage warehouse development and deployment.

Claude Code is the primary AI development agent.

This is a personal learning and demonstration project. It must be portable to a future corporate environment.

## 2. Development environment

- Operating system: Linux
- IDE: Visual Studio Code
- Source control: GitLab.com private project
- Database: Microsoft SQL Server 2022 Developer Edition in Docker
- Database deployment: SQL Database Projects and SqlPackage/DACPAC
- ETL: T-SQL stored procedures
- Orchestration: Python
- Testing: pytest and SQL integration tests
- SQL quality: SQLFluff
- CI/CD: GitLab CI/CD

Do not introduce Kubernetes, Airflow, cloud infrastructure or additional platforms unless explicitly approved.

## 3. Sample data

Use Microsoft's AdventureWorks sample databases.

- AdventureWorks: OLTP source.
- AdventureWorksDW: reference warehouse.

Create a separate project-owned database named DwhDemo.

Do not modify the Microsoft sample databases.

Do not commit database backup files to Git.

Provide reproducible setup and restore instructions.

## 4. Target architecture

Implement the following logical architecture:

1. AdventureWorks OLTP source.
2. Staging and warehouse transformations.
3. SQL Server warehouse database.
4. SQL Database Project containing version-controlled database objects.
5. Python ETL runner.
6. Automated SQL and Python testing.
7. DACPAC build and deployment.
8. GitLab CI/CD pipeline.
9. UAT deployment environment.
10. Backup, recovery and release documentation.

## 5. Business demonstration scenario

Implement a product and internet sales warehouse workload.

The demonstration must:

- Extract product, category and sales information from AdventureWorks.
- Build a product category dimension.
- Build or update the product dimension.
- Load a representative internet sales fact dataset.
- Track ETL execution using batch IDs, timestamps, status and row counts.
- Support safe reruns of ETL batches.
- Include data-quality checks.

The warehouse should use clear surrogate-key and business-key conventions.

## 6. Database engineering requirements

Use an SDK-style SQL Database Project.

Organize database objects into folders for:

- Tables
- Views
- Stored procedures
- Functions
- Schemas
- Security

The project must compile and generate a DACPAC.

Do not suppress compilation errors indiscriminately.

Do not delete database objects simply to make the project build.

Use explicit schemas, deterministic object names and appropriate constraints.

## 7. ETL requirements

Use T-SQL for transformations and Python for orchestration.

The Python runner must:

- Connect to SQL Server using configurable environment variables.
- Execute transformation procedures in the correct order.
- Capture execution results.
- Return a non-zero exit code on failure.
- Support repeatable execution.
- Avoid storing credentials in source code.

## 8. Testing requirements

Implement:

- SQL project compilation.
- SQL linting.
- Python static checks.
- Python unit tests.
- Database integration tests.
- Data-quality tests.
- Deployment smoke tests.

Data-quality tests must include:

- Duplicate business-key detection.
- Null-key detection.
- Referential integrity.
- Sales reconciliation.

Tests must be repeatable and use deterministic fixtures where possible.

## 9. GitLab workflow

Use this branching model:

- main: release baseline.
- develop: integration branch.
- feature branches: created from develop.
- Merge requests: target develop.
- UAT: deployment from develop.
- Release tags: identify accepted release versions.

The pipeline must:

1. Validate source code.
2. Build the SQL Database Project.
3. Produce a DACPAC artifact.
4. Deploy to a disposable SQL Server in CI.
5. Execute integration and data-quality tests.
6. Provide a manually approved UAT deployment.

Do not implement automatic production deployment.

## 10. Recovery requirements

Implement a documented recovery strategy.

Before a UAT deployment:

- Verify target database.
- Generate a deployment report.
- Create a pre-deployment backup.
- Publish the DACPAC.
- Run smoke tests.
- Record deployment metadata.

Provide a tested backup and restore procedure.

Do not assume DACPAC publishing can always be reversed.

Require explicit human approval for destructive deployment and restore operations.

## 11. AI development requirements

Claude Code must work as a disciplined software engineering agent.

For each significant task:

1. Inspect the existing repository.
2. Identify dependencies.
3. Explain the proposed implementation.
4. Define acceptance criteria.
5. Identify risks.
6. Implement in small increments.
7. Run tests and builds.
8. Fix failures.
9. Review the Git diff.
10. Report completed work and remaining issues.

Do not claim tests passed unless they were actually executed.

Do not make assumptions about database objects without inspecting the source database or schema definitions.

## 12. Security requirements

This is a personal demonstration environment.

Use only public or sample data.

Never access corporate databases, repositories, credentials, internal documentation or systems.

Never commit:

- Passwords
- API keys
- Tokens
- Environment files
- Database backups
- Personal information

Do not push, merge or deploy without explicit approval.

## 13. Expected deliverables

The completed repository must contain:

- Docker Compose environment.
- SQL Database Project.
- Warehouse schema.
- ETL stored procedures.
- Python orchestration code.
- Automated tests.
- GitLab CI/CD pipeline.
- DACPAC deployment scripts.
- Backup and recovery scripts.
- Claude Code instructions and skills.
- Architecture documentation.
- Development guide.
- Deployment runbook.
- End-to-end demonstration script.

## 14. Definition of done

A developer must be able to clone the repository, follow the documented setup instructions, start SQL Server, restore the sample databases, build the SQL project, execute the ETL process, run tests and deploy the DACPAC to UAT.

The demonstration must show a complete feature change from Git feature branch through CI validation and UAT deployment, including a simulated failure and recovery.

Prioritize a working, tested and reproducible implementation over architectural complexity.