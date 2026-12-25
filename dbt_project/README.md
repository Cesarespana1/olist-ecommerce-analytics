# dbt project

This project transforms the Olist raw tables in PostgreSQL into a tested dimensional model and five Power BI reporting tables.

## Run dbt

From the repository root, load the local environment variables before running dbt. `profiles.yml` reads the PostgreSQL credentials through `env_var()`.

```bash
set -a; source pipeline/.env; set +a
cd dbt_project
uv run dbt deps
uv run dbt build
```

Run dbt through `uv run dbt` so the project uses the configured dbt Core and PostgreSQL adapter.

## Project layers

- `models/staging/` casts and cleans the nine source tables.
- `models/marts/` builds six dimensions and three fact tables. Fact tables connect through `dim_orders`; they do not join directly to each other.
- `models/reporting/` contains five materialized tables at the grain needed by the Power BI pages.
- `analyses/` contains the SQL business-question analyses and their findings. Analyses are not materialized and do not appear as model nodes in the dbt lineage graph.

Reporting tables are materialized as tables for Power BI. Rebuild them after upstream model changes with:

```bash
uv run dbt run --select path:models/reporting
```

## Tests and docs

The current suite has 221 data tests: 200 pass, 21 are documented source-data warnings, and 0 error. Run tests alone with:

```bash
uv run dbt test
```

Generate the interactive dbt documentation and lineage graph with:

```bash
uv run dbt docs generate --static
```

Open `target/static_index.html` in a browser. The project-wide lineage graph includes all dbt model nodes; use the graph filters to focus the view for screenshots.
