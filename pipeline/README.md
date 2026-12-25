# Data ingestion pipeline

`load.py` downloads the public Olist Brazilian E-Commerce dataset with `kagglehub` and loads its nine CSV files into the PostgreSQL `raw` schema. It streams each file in 1,000-row chunks. On a full run, it replaces each destination table on the first chunk and appends later chunks.

## Configure and run

1. Copy the environment template and set the PostgreSQL password:

   ```bash
   cp pipeline/.env.example pipeline/.env
   ```

2. From the repository root, load the values into the shell. Docker Compose uses `HOST_PORT` from the shell when publishing the database port, and dbt uses the shell variables for its connection profile.

   ```bash
   set -a; source pipeline/.env; set +a
   ```

3. Start PostgreSQL and run the ingestion service:

   ```bash
   docker compose up -d --wait postgres
   docker compose up pipeline
   ```

The pipeline container waits for PostgreSQL's health check before loading. On Windows, run these commands in Git Bash. If local port 5432 is already in use, set `HOST_PORT` and `PORT` to an available port in `pipeline/.env`, then source the file again.

## Implementation

- Dependencies are managed by `uv` in `pyproject.toml` and installed in the pipeline Docker image.
- `load.py` creates the `raw` schema if needed, downloads the dataset, and reports successful and failed table loads.
- The nine source files are customers, geolocation, order items, order payments, order reviews, orders, products, sellers, and product category translations.
- The pipeline requires no Kaggle API token for this public dataset.
