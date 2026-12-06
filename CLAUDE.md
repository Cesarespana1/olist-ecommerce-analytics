Project: Olist E-Commerce Analytics Pipeline
Objective

Portfolio project for Data Analyst / Data Engineer (junior) roles. End-to-end pipeline using the public Olist (Brazilian E-Commerce) dataset, going from raw ingestion to a business dashboard, applying real practices used by production data teams: containerized infrastructure, version-controlled transformations, data quality tests, and a clear separation between layers.

Author: César Alejandro España Aragón — Computer Engineer, currently working as an Administrative Assistant, transitioning toward Data Analyst/Data Engineer roles.

Dataset
Source: https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce
9 CSV files: customers, geolocation, order_items, order_payments, order_reviews, orders, products, sellers, product_category_name_translation
An order can have multiple items, and each item can be fulfilled by a different seller.
customer_id is unique PER ORDER. customer_unique_id identifies the actual person and allows detecting repeat customers.
An order can have multiple payments (payments is 1:N relative to orders).
Reviews are generated after delivery (or after the estimated delivery date).
Tech stack
Docker Compose → PostgreSQL 15 container + a containerized pipeline service
Python (pandas, sqlalchemy) → raw ingestion script (pipeline/load.py)
uv → Python dependency management for the pipeline service (pyproject.toml + uv.lock, replacing requirements.txt), also used inside its Dockerfile to install deps
kagglehub → automated dataset download (no manual download)
dbt → transformation layer (staging → marts), with data quality tests
Power BI → final dashboard (already used at his current job)
Pipeline architecture
Olist CSVs (Kaggle, via kagglehub)
        ↓
Docker Compose → Postgres container
        ↓
Ingestion script (pipeline/load.py, containerized as its own Docker Compose service) → "raw" schema (data as-is)
        ↓
dbt:
  models/staging/      → cleanup, correct types, 1 model per raw table
  models/marts/         → final star schema (see below)
  models/reporting/     → rpt_* tables, one per dashboard grain (materialized as TABLES)
  tests/                → uniqueness, not-null, referential integrity
        ↓
Power BI (connected to the rpt_* tables and the marts in Postgres)
Star schema (final)

Design rule applied: a number that can be summed/averaged/counted is a fact; everything else (categories, dates, descriptive identifiers) is a dimension. No fact table connects directly to another fact table — all of them go through dim_orders, which acts as a bridge dimension (this avoids the "fan-out"/row duplication problem in Power BI).

dim_customers

customer_key (PK), customer_id, customer_unique_id, customer_zip_code_prefix, customer_city, customer_state

dim_sellers

seller_key (PK), seller_id, seller_zip_code_prefix, seller_city, seller_state

dim_products

product_key (PK), product_id, product_category_name_english (via product_category_name_translation), product_weight_g, product_length_cm, product_height_cm, product_photos_qty

dim_date

date_key (PK), full date, day, month, year, day of week

dim_geolocation (built — used for map visuals in Power BI)

geo_zip_code_prefix (PK), geolocation_city, geolocation_state, geolocation_lat (averaged), geolocation_lng (averaged) ⚠️ Note: the same zip_code_prefix has multiple rows in the original CSV, so EVERY non-key column must be aggregated or joins will duplicate rows. 19,015 distinct zip prefixes expand to 27,912 distinct (zip, city, state) combinations, because Brazilian city names appear with inconsistent accents and punctuation (zip 13318 alone has five spellings spanning two town names). Resolved with avg() for the coordinates and mode() within group for city and state — mode() picks the most frequent spelling, whereas min() would have returned a different town entirely. Result is exactly one row per zip prefix, enforced by a unique test. Joins to dim_customers / dim_sellers on their zip_code_prefix columns — but NOTE that join is a Power BI relationship, not a dbt ref(): no model references dim_geolocation, so it shows as a DEAD END in the lineage graph (raw -> stg_geolocation -> dim_geolocation -> nothing). That is intentional on two counts: the zip join belongs in the BI semantic layer, and the model is being kept as the seed for a future cloud-lake project where it will be ingested and queried directly. Be ready for "why is this table here if nothing uses it?" — it is the one orphan a reviewer will spot in the graph. Practical upside: since nothing depends on it, the view cascade-drop hazard does not apply to this model.

dim_orders (BRIDGE dimension — from olist_orders_dataset)

order_id (PK), customer_key (FK), order_status, purchase_date_key, approved_date_key, delivered_carrier_date_key, delivered_customer_date_key, estimated_delivery_date_key (FKs → dim_date, each in a different role), is_delayed (calculated), days_from_estimate (calculated), actual_delivery_days (calculated)

All three calculated columns cast BOTH timestamps to ::date before comparing/subtracting. Two bugs this fixes: (1) timestamp - timestamp returns an INTERVAL in Postgres ("8 days 04:23:11"), not an integer, so actual_delivery_days was never a day count until the cast; (2) order_estimated_delivery_date is stored at 00:00:00, so a timestamp comparison flagged any order delivered later in the day ON the promised date as delayed, while days_from_estimate called it 0 — the two columns contradicted each other. With both on ::date they agree by construction; the check is that min(days_from_estimate) where is_delayed is 1, never 0. days_from_estimate = delivered - estimated, so negative = early. Observed range -147 to 188.

fact_order_items (grain: order item — from olist_order_items_dataset)

order_item_id (part of the grain), order_id (FK → dim_orders), product_key (FK), seller_key (FK), shipping_limit_date_key (FK → dim_date), price (fact), freight_value (fact)

fact_payments (grain: payment — from olist_order_payments_dataset)

order_id (FK → dim_orders), payment_sequential, payment_type, payment_installments, payment_value (fact)

fact_reviews (grain: review — from olist_order_reviews_dataset)

review_id (PK), order_id (FK → dim_orders), review_score (fact), review_comment_title, review_comment_message, review_creation_date_key, review_answer_date_key (FKs → dim_date)

Business questions to answer
How strong is the relationship between delivery delay (estimated vs. actual date) and review score?
Which product categories and regions generate the most revenue, and which have the worst satisfaction rates?
Are there repeat customers (using customer_unique_id), and what differentiates them from one-time buyers?
Is payment method related to order value or customer satisfaction?
Which sellers perform best combining volume, delivery time, and review scores?
Folder structure
Note: there is deliberately NO models/intermediate/ layer. The staging models are thin
enough that marts read directly from them; adding an empty layer would be cargo-culting.

olist-ecommerce-analytics/
├── docker-compose.yml          postgres (healthcheck) + pipeline (depends_on: service_healthy)
├── .gitignore
├── CLAUDE.md
├── README.md                   written — lineage graph embedded; Power BI screenshots pending
├── pipeline/
│   ├── .env                    gitignored, never committed
│   ├── .env.example            committed — placeholders for the 5 Postgres vars + HOST_PORT
│   ├── load.py                 chunked streaming ingestion → "raw" schema
│   ├── Dockerfile              uv-based image
│   ├── pyproject.toml          uv-managed, replaces requirements.txt
│   └── uv.lock
├── dbt_project/
│   ├── dbt_project.yml
│   ├── profiles.yml            committed — reads env vars via env_var(), no secrets
│   ├── packages.yml            dbt_utils
│   ├── package-lock.yml
│   ├── pyproject.toml          uv-managed (this is why dbt runs as `uv run dbt`)
│   ├── uv.lock
│   ├── models/
│   │   ├── staging/            sources.yml + 9 stg_* models (1 per raw table)
│   │   │                       schema.yml (74 tests) + 9 stg_* models
│   │   ├── marts/              schema.yml (80 tests) + 9 models:
│   │   │                       dim_customers, dim_date, dim_geolocation, dim_orders,
│   │   │                       dim_products, dim_sellers,
│   │   │                       fact_order_items, fact_payments, fact_reviews
│   │   └── reporting/          schema.yml (67 tests) + 5 tables: rpt_orders (BQ1+BQ4),
│   │                           rpt_customers (BQ3), rpt_category_satisfaction + rpt_state_satisfaction (BQ2),
│   │                           rpt_seller_scores (BQ5)
│   ├── analyses/               bq1_delivery_delay_review_score.sql, bq1_delay_review_correlation.sql,
│   │                           bq2_category_revenue_satisfaction.sql, bq2_region_revenue_satisfaction.sql,
│   │                           bq2_region_lateness_check.sql, bq3_repeat_distribution.sql,
│   │                           bq3_first_purchase_comparison.sql, bq3_repeat_rate_by_first_delivery.sql,
│   │                           bq4_payment_method_value_satisfaction.sql, bq4_installments_value_correlation.sql,
│   │                           bq5_best_sellers.sql
│   │                           (compiled with ref(), never materialized; one query per file, bqN_ prefix)
│   ├── scratch/                gitignored via *.session.sql — exploration only. Deliberately OUTSIDE
│   │                           every configured dbt path: a .sql file under models/ or analyses/ would
│   │                           be parsed as a node. No ref() here (never compiled); move finished
│   │                           queries to analyses/ and delete them from scratch, so only one copy exists
│   ├── macros/                 empty
│   ├── tests/                  empty (no singular tests; all are generic, in schema.yml)
│   └── target/                 gitignored — holds static_index.html for dbt docs
├── powerbi/
│   └── dashboard.pbix         ⬜ Pending
└── screenshots/
    └── lineage-graph.png       committed — note the HYPHEN, not an underscore
Current project status
Dataset explored and columns confirmed (customer_id vs customer_unique_id, order_items grain, payments 1:N)
Star schema designed and validated (see above)
.gitignore written
docker-compose.yml written and working (postgres service with pg_isready healthcheck + pipeline service with depends_on: service_healthy)
pipeline/ uses uv (pyproject.toml + uv.lock) instead of requirements.txt, including inside its Dockerfile
pipeline/load.py written and working: chunked streaming ingestion (pd.read_csv iterator), logging, idempotent head(0)/replace then append, all 9 raw tables loaded
dbt project initialized and connected to Postgres (dbt Core 1.12.0 + dbt-postgres 1.11.0; note dbt Fusion does not support Postgres, so run dbt via `uv run dbt` from dbt_project/)
Staging models written — 9 models, 1 per raw table, with explicit type casting
Mart models written — full star schema, 9 marts (dim_customers, dim_date, dim_geolocation, dim_orders, dim_products, dim_sellers, fact_order_items, fact_payments, fact_reviews)
dbt tests written — 221 tests (74 staging + 80 marts + 67 reporting): 200 pass, 21 documented warnings, 0 errors. Before the reporting layer it was 154 (133 pass). Went from 152 to 154 when days_from_estimate gained a not_null (the 21st warning: same 8 undated delivered orders) and an accepted_range
dbt docs generated (lineage graph viewable via target/static_index.html; port forwarding in Codespaces is unreliable, download the static file and open it locally)
pipeline/.env.example written (POSTGRES_USER, POSTGRES_PASSWORD, POSTGRES_DB, HOST, PORT). KAGGLE_API_TOKEN was dropped — it was read by nothing (load.py reads only the 5 Postgres vars, and kagglehub authenticates via ~/.kaggle/kaggle.json or KAGGLE_USERNAME/KAGGLE_KEY, never that name)
dbt_project/profiles.yml now lives in the repo instead of ~/.dbt/, using env_var() so it holds no credentials. ~/.dbt/profiles.yml deleted so there is no stale fallback. This closed a gap that was never on this list: before it, a clone could not run dbt at all
staging schema.yml written — 74 tests. Split rationale: staging asserts what the source and the casting own (natural-key uniqueness, composite grains, accepted_values, accepted_range, source referential integrity), marts asserts what the dimensional model itself creates (surrogate keys, FKs into dims, calculated columns). Passthrough not_null tests were REMOVED from marts to stop duplicating what staging now covers
Source referential integrity added at staging (6 relationships tests, all 0 orphans): order_items to orders/products/sellers, payments to orders, reviews to orders, orders to customers. Rationale specific to this project: load.py is a CHUNKED streaming loader, so an interrupted load leaves orphan rows — this is the layer that answers "did the ingestion actually finish?" Marts relationships tests cannot catch it, since they check FKs against dims staging already built
Business question 1 answered in SQL (dbt_project/analyses/bq1_*): bucketed per-order average score plus Pearson r = -0.27 (r² ≈ 0.07, n = 95,824 reviewed delivered orders). Scores are flat on the early side (4.32 -> 4.04) and drop ~1 star crossing the promised date (4.04 -> 2.99), flooring near 1.7. Findings and caveats live in the analysis files themselves
Business question 2 answered in SQL (dbt_project/analyses/bq2_*): revenue = GMV (sum(price); Olist's commission is not in the data, freight shown separately). Satisfaction ranked with a Bayesian average because group sizes range 2 to 9,295 — prior_weight = median reviewed orders per group (242 for categories, 895 for states), prior_mean at the matching grain (4.108 pair grain / 4.117 order grain). Category sensitivity check at half/double the weight: the worst 4 and best 4 hold at every value, only the 5th slot moves. Overlaps: bed_bath_table (3rd by GMV, 3rd-7th worst depending on weight) and Rio de Janeiro (2nd by GMV, worst state). Lateness check: most of the gap between states disappears among on-time orders (RJ -0.20 -> -0.04, AL -0.11 -> 0.00); Bahia is the exception (-0.18 -> -0.11). Branch reconciliation: 99,002 (order, category) pairs = 98,264 reviewed + 738 unreviewed; 98,199 orders = 97,467 reviewed + 732 unreviewed
Business question 3 answered in SQL (dbt_project/analyses/bq3_*). Definition decision found in the data: of 2,888 customers with 2+ non-canceled orders, 823 placed ALL of them on the same day (one session split across sellers), so "repeat" = purchases on 2+ distinct days (session = purchase day, via dense_rank). Full population: 2,065 of 94,990 (2.17%). That is understated by right-censoring, so the comparison files use a cohort: first purchase <= 2018-03-01 (data effectively ends 2018-08-29; only 1 qualifying order in Sep/Oct), giving every customer 6+ months to return -> 1,629 of 56,885 (2.86%). Cutoff sensitivity: none 2.17% / Apr 2.72% / Mar 2.86%, every difference keeps its direction. First-session comparison (one-time vs repeat): median value R$86.99 vs R$87.90 (no difference; means differ ~R$10 because one-time has more very expensive orders), score 4.08 vs 4.24, late 6.82% vs 4.56% (gap ~4.3 SE). Other direction: repeat rate 2.94% after an on-time first delivery vs 1.94% after a late one (73 people, gap ~4 SE); SP-only check keeps the gap (3.19% vs 2.13%). The NULL-lateness group (1,119) is first orders that never arrived (stuck in shipped/processing/invoiced), avg score 1.78. Count nuance: 94,990 (distribution, from dim_orders) vs 94,982 (comparison, inner join to items drops the 8 item-less orders). Distinct sellers/products per session must be counted from item rows across the session (session_items CTE), never by summing per-order distinct counts
Business question 4 answered in SQL (dbt_project/analyses/bq4_*). One method per order = largest payment (row_number, payment_sequential tiebreaker; no different-type ties exist). Only 2,211 orders mix types (2,210 credit_card+voucher), out of 2,920 with 2+ payment rows. order_value = sum(payment_value), matches items+freight within R$0.01 on 97,897 of 98,198 orders. Credit card orders are larger (median R$109.51 vs R$81-94), satisfaction is flat across methods (4.09-4.19, only debit borderline at ~2 SE). Installments vs payment value on credit card payments (payment grain, because installments belong to a payment): Pearson r = 0.377, r² = 0.142, n = 75,905; order-level r identical; Spearman 0.473 (skew weakens Pearson). Data quirks found: 80 orders whose payment_sequential starts above 1 (gaps only at the start, payments still sum to items+freight — likely unrecorded failed attempts), 1 order with no payments, not_defined's 3 payments are all on canceled orders, 99.2% of orders have a review (far above real survey rates — the public dataset looks sampled with reviews in mind)
Business question 5 answered in SQL (dbt_project/analyses/bq5_best_sellers.sql; header and findings written by the user, SQL drafted by Claude at the user's request). Composite score from three percent_rank() parts: Bayesian review score, Bayesian late-handover rate, volume (order count). Delivery = carrier HANDOVER vs shipping_limit_date (the only delivery step the seller controls), late if any of the seller's items in the order was late, counted once per (seller, order). A review on a multi-seller order (1.3% of orders) counts for every seller on it. Minimum 20 orders -> 814 of 3,053 sellers, 87.8% of (seller, order) pairs; seller median is 7 orders, max 1,847. Priors from the ranked sellers: weight 52 for both parts, mean score 4.099, late rate 5.44%. Main weights B = 45 review / 30 handover / 25 volume, compared against A 30/30/40 and C equal thirds: 8 of the top 10 are the same under all three, top 5 identical (only #1/#2 swap under A, 0.2 points apart). Part correlations: review-handover 0.44, review-volume 0.00 (the data argument for volume getting the lowest weight). The 10 largest sellers rank 30th-466th under B (largest is 258th, score 3.95). Min 30 (634 sellers) keeps 9 of the B top 10. #1 under B: c3cfdc64... (PR), 278 orders, plain 4.47 -> Bayesian 4.41, late 0.72% -> 1.46%. Exploration queries live in scratch/bq5_best_sellers.session.sql (gitignored)
Reporting layer built (models/reporting/, 5 rpt_* models, 67 tests). Why it exists: analyses are never materialized, so Power BI cannot see them, and their hardest logic (one score per order, purchase-day sessions, cohort, Bayesian averages, percent_rank scoring) would be fragile and untestable in DAX. Rule: keep the FINEST grain a page needs and pre-compute only what DAX does badly, so slicers keep working. It does NOT contradict the "no intermediate layer" rule: intermediate models feed other models, reporting models feed the dashboard. rpt_seller_scores was written by the user; the other four by Claude at the user's request. Each one was verified to reproduce its analysis output EXACTLY (BQ1 buckets, BQ4 methods, all three BQ3 tables, BQ2 tables diffed row by row). Design points:
  rpt_orders: ALL 99,441 orders, no status filter, because BQ1 (delivered + days_from_estimate not null) and BQ4 (not canceled/unavailable) filter differently. Each Power BI page filters on in_bq1_scope / in_bq4_scope instead. delay_bucket_order exists because Power BI sorts text alphabetically: use "Sort by column". Power BI has no CORR, so show the BQ1 r = -0.27 as a text card rather than a DAX Pearson measure.
  rpt_customers: 94,990 people. in_cohort gives 56,893, but the comparison analyses show 56,885 because 8 cohort people have a first session with no item rows (dropped by the analyses' inner join). in_comparison_scope = in_cohort AND first session with items, so the dashboard gets 56,885 without anyone remembering the 8.
  rpt_seller_scores / rpt_category_satisfaction / rpt_state_satisfaction: ranks and percentiles are computed over the whole population and do NOT recalculate under Power BI filters. Say so in each page subtitle. For "rank within the selection", use a DAX RANKX measure next to the stored national rank.
  rpt_state_satisfaction also carries the bq2 LATENESS CHECK (added for the BQ2 detail page): late_rate_pct, bayesian_gap, on_time_reviewed_orders, on_time_bayesian_score, on_time_bayesian_gap. Two priors (all orders: weight 895, mean 4.117; on-time: weight 828, mean 4.291), each gap measured against its own mean. Diffed against analyses/bq2_region_lateness_check.sql: all 27 states identical. Key read: RJ and BA have the same late rate (~11.9%), but on-time orders close RJ's gap (-0.20 -> -0.04) and not BA's (-0.18 -> -0.11). +6 tests (61 -> 67 reporting).
  Materialized as TABLES (dbt_project.yml: reporting: +materialized: table): faster Power BI refresh, and a table is not cascade-dropped when an upstream view is rebuilt. The cost is staleness: always rebuild with `dbt run --select <mart>+`.
  `dbt ls --resource-type test --select marts` now prints 83, not 80, because the 3 reporting relationships tests (to dim_sellers, dim_orders, dim_customers) touch both layers. The real split is 74 / 80 / 67 = 221.
REMAINING: Power BI dashboard answering the 5 business questions (Q1 visuals must reproduce the bq1 bucket table exactly — it is the reference answer)
README.md written — overview, architecture, star schema, full setup-from-clone instructions (including the `set -a; source pipeline/.env; set +a` step and why it is required), a "what the tests actually found" section carrying the six investigations, and the testing-decisions list. Every figure in it was re-verified against the live database rather than copied from this file
screenshots/lineage-graph.png captured and embedded in the README, with a short read-off explaining the two properties the graph proves (no fact-to-fact edge, dim_date has no upstream) and why dim_geolocation is a leaf. Note the filename uses a HYPHEN
REMAINING: Power BI dashboard screenshots for the README (the dashboard section still carries a visible "in progress" line, so nothing renders broken until the images exist)
REMAINING: rotate the Kaggle API token. It was printed into a session transcript while reading pipeline/.env. It was never committed (verified with git log --all -- pipeline/.env) and the unused KAGGLE_API_TOKEN line has since been deleted from pipeline/.env, so this is precautionary rather than urgent — but the value was exposed, so rotate it anyway.

dbt operational notes (learned the hard way — not derivable from the code)

Run dbt as `uv run dbt` from inside dbt_project/. A bare `dbt` resolves to dbt Fusion 2.0, which refuses Postgres outright ("the 'postgres' adapter is not yet supported by dbt Fusion"). This also blocks the official dbt VS Code extension. EXCEPTION on the Windows machine with Smart App Control — there `uv run` must NOT be used; activate the venv and run `dbt` directly. See the SMART APP CONTROL entry in the Windows section for why.

Views cascade-drop. Every model is materialized as a view, so rebuilding an upstream model DROPS all of its downstream views. Rebuilding dim_date silently destroyed all three fact tables — twice. Always rebuild descendants with `dbt run --select <model>+` (the trailing + means "and everything downstream").

`dbt build` stops downstream work when a test errors. One failing dim_orders test produced SKIP=34, so the fact models never got rebuilt. Combined with the cascade-drop above, this leaves fact views MISSING from the database while the run output still looks mostly fine. If tests suddenly fail with "relation does not exist", this is why — re-run the models, don't debug the tests.

A malformed test definition fails SILENTLY. A data_tests: block written as a YAML mapping instead of a list was discarded with no error and no warning — the tests simply did not exist. `dbt ls --resource-type test --select <model>` is the only reliable way to confirm a test is real. Always run it after adding tests.

dbt does NOT read .env. pipeline/load.py calls load_dotenv(), so the pipeline picks up pipeline/.env by itself; dbt has no equivalent. env_var() reads the process environment, so the vars must be exported into the shell first (`set -a; source ../pipeline/.env; set +a` from dbt_project/) or every one comes back empty. Symptom of getting this wrong: env_var('POSTGRES_PASSWORD') uses the one-argument form, which hard-fails at PARSE time ("Env var required but not provided"). A "Connection test: [ERROR] / Database Error" instead means the vars resolved fine and the problem is the database — usually that the Postgres container is not running.

profiles.yml resolution order: --profiles-dir flag, then DBT_PROFILES_DIR, then the current working directory, then ~/.dbt/. Because dbt is run from inside dbt_project/, the committed file wins automatically with no flag. `dbt debug` prints a "Using profiles.yml file at ..." line — read it to confirm which one loaded. Also note env_var() always returns a string, so `port` needs a `| int` filter or dbt rejects the type.

`dbt build` TOTAL is a NODE count, not a test count. It runs models and tests together, so a `dbt build` TOTAL is 23 models + the test count, while `dbt test` TOTAL is tests only. Current figures come from `dbt test`: 221 tests, 200 pass, 21 warn, 0 errors. Confirm the split with `dbt ls --resource-type test --select staging|marts|reporting` (74 / 83 / 67; marts shows 83 because 3 reporting relationships tests are counted under both layers). This file and the draft README once claimed "107 tests" by misreading a build summary — never quote a build TOTAL as a test count anywhere public.

Timestamp not_null tests must be scoped PER COLUMN, not with one shared where clause. Each order timestamp becomes mandatory at a different lifecycle stage (created -> approved -> invoiced/processing -> shipped -> delivered, with canceled/unavailable as exits), so each needs its own scope:
  order_approved_at             where order_status not in ('created','canceled')   -> 14 nulls (was 160)
  order_delivered_carrier_date  where order_status in ('delivered','shipped')      -> 2  nulls (was 1,783)
  order_delivered_customer_date where order_status = 'delivered'                   -> 8  nulls (was 2,965)
Rule for the exclusion list: exclude a status only when NULL is semantically CORRECT there, never because it happens to be null often. 'created' is excluded because the payment never cleared (2 of those 5 are boleto, which is issued at checkout and frequently never paid); 'canceled' because it straddles both lifecycles (141 null, 484 with timestamps). Statuses with zero nulls (shipped, invoiced, processing, approved, unavailable) stay INSIDE the scope — a passing assertion is the point, not something to optimise away. The same three scopes are mirrored in marts on approved_date_key / delivered_carrier_date_key / delivered_customer_date_key; keep the two layers identical or they report different numbers for the same rule. is_delayed in dim_orders needs the same treatment (2,965 -> 8).

A `where` clause is raw SQL passed straight through — dbt cannot validate it. `order_status not in 'canceled'` parsed as valid YAML, compiled fine, and only failed at execution with "syntax error at or near". NOT IN always needs a parenthesised list, even for one value.

review_id duplication, verified: 789 review_ids appear more than once (814 rows beyond the first; 98,410 distinct ids across 99,224 rows). Both numbers are correct under different definitions — pick one and use it consistently. Checked every group: a repeated review_id NEVER spans two customer_unique_ids, so it is one satisfaction survey sent per customer covering several of their orders, not colliding ids. Magnitude is honest: the global average moves only 4.0864 -> 4.0888 when deduplicated. What it actually distorts is review COUNTS (off by 814) and small-group averages, and it makes the rows non-independent for business question 1.

Running on Windows (verified end to end on a second machine, Git Bash + Docker Desktop)
Use Git Bash, not PowerShell — `set -a; source pipeline/.env; set +a` is bash syntax. Docker Desktop publishes container ports straight to Windows localhost, so Power BI needs no tunnel. uv must be installed separately on Windows (`winget install --id=astral-sh.uv -e` from PowerShell, then REOPEN the terminal so PATH refreshes) — it only ever existed in the Codespace.

SMART APP CONTROL BLOCKS uv's VENV INTERPRETER. Out of nowhere, `uv run dbt` started failing with "Failed to query Python interpreter ... Una directiva de Control de aplicaciones bloqueó este archivo. (os error 4551)". Nothing in the project changed — uv had auto-updated to 0.12.18 (built 2026-09-22), and Windows Smart App Control blocks binaries it has no reputation data for, so a freshly released uv ships a freshly unknown binary. Confirm SAC is the cause by reading `VerifiedAndReputablePolicyState` at `HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy` — 1 means enforcing, 2 evaluation, 0 off.

The block is NARROW, which is what makes the fix cheap. `.venv/Scripts/python.exe` under uv is a ~47 KB LAUNCHER TRAMPOLINE, not a real interpreter, and only that file is blocked. The uv-managed base interpreter (~91 KB, `AppData\Roaming\uv\python\cpython-3.13-...`) runs fine, and so does pip's own ~47 KB `dbt.exe` console-script launcher — pip's launcher template has established reputation, uv's has not. Diagnose by size: 47 KB at `.venv/Scripts/python.exe` means trampoline, ~241 KB means a real copied interpreter.

Fix, from dbt_project/, WITHOUT touching Smart App Control:
  <path-to-uv-managed-python>\python.exe -m venv .venv
  uv export --no-hashes --format requirements-txt > requirements-lock.txt
  uv pip install -r requirements-lock.txt
stdlib `venv` COPIES the real python.exe instead of installing a trampoline, and the copy inherits the base interpreter's trust. Deleting the old .venv first is optional and arguably worse — leaving it in place lets `venv` overwrite the trampoline while site-packages survive, so the reinstall step has nothing to do (it reports "Checked 59 packages" and installs nothing). Confirm it took by checking that pyvenv.cfg has LOST its `uv = <version>` key and gained stdlib's `executable`/`command` keys. requirements-lock.txt is derived from uv.lock, not a second source of truth — delete or gitignore it.

CONSEQUENCE, and the reason line 142 carries an exception: do NOT go back to `uv run dbt` on this machine. `uv run` syncs the environment before running and will rebuild the trampoline venv, putting the block right back. Use `source .venv/Scripts/activate` then a bare `dbt` — which also dodges the dbt Fusion problem, since the venv's dbt wins on PATH. If a pip launcher ever gets blocked too, `python -m dbt.cli.main` bypasses every .exe shim.

UPDATE 2026-10-15: it happened. The SAME unchanged `.venv/Scripts/dbt.exe` (47,616 bytes, written 2026-09-22) that ran fine on 2026-10-01 is now blocked with the same "Control de aplicaciones" error — SAC reputation is not stable over time, so a launcher that passes today can fail later with no file change. Git Bash reports it as a bare "Permission denied", which does not look like SAC at all. Use `.venv/Scripts/python.exe -m dbt.cli.main <command>` from dbt_project/ (after exporting the .env vars); it prints a harmless "found in sys.modules" RuntimeWarning. The venv's python.exe (a real copied interpreter) is still allowed.

UPDATE 2026-11-21: the venv's own copied python.exe is now blocked too ("Unable to create process ... Una directiva de Control de aplicaciones bloqueó este archivo"), so `.venv/Scripts/python.exe -m dbt.cli.main` no longer works. What still works, from dbt_project/ after exporting the .env vars: run the uv-managed BASE interpreter with the venv's packages on PYTHONPATH:
  PYTHONPATH="$(cygpath -w "$PWD/.venv/Lib/site-packages")" /c/Users/USUARIO/AppData/Roaming/uv/python/cpython-3.13.15-windows-x86_64-none/python.exe -m dbt.cli.main <command>
Verified with `compile --select bq5_best_sellers`. The pattern holds: SAC keeps trusting the base interpreter while every copy or launcher eventually loses reputation.

Smart App Control CAN be turned off (Windows Security -> App & browser control), which would end this whole class of problem permanently — but it is IRREVERSIBLE without a clean Windows reinstall, so it was deliberately not done. The venv rebuild above takes two minutes and leaves SAC intact.

PORT CONFLICT, the big one. Docker reported `0.0.0.0:5432->5432/tcp` and the container was healthy, yet every host-side connection failed auth while `docker compose exec psql` worked fine. Cause: a PostgreSQL service installed natively on Windows was also on 5432 and won. On Linux Docker would fail to bind; on Windows both can bind and the native service takes precedence. So a successful-looking PORTS column does NOT prove you are reaching the container. Signature of this bug: container-internal queries work, host-side auth fails, and changes made via `docker compose exec` (ALTER USER, ALTER SYSTEM) have no effect on what the client sees — because they are two different servers. Fix: move the HOST side only. docker-compose.yml now publishes `"${HOST_PORT:-5432}:5432"`, so set HOST_PORT=5433 and PORT=5433 in .env — no file edit, and the Codespace keeps 5432 by default. GOTCHA: Compose reads HOST_PORT from the SHELL ENVIRONMENT, not from pipeline/.env via env_file: (env_file feeds the container, not Compose's own variable substitution). So `set -a; source pipeline/.env; set +a` must run BEFORE `docker compose up`, or the port silently falls back to 5432. The README step order was rearranged for this reason. The container keeps 5432 internally so the pipeline service and exec are unaffected, and no -v is needed so the raw tables survive.

NON-ENGLISH POSTGRES BREAKS EVERY ERROR MESSAGE. On a Spanish Windows install the server's errors come back Latin-1 encoded and psycopg2 decodes them as UTF-8, so EVERY connection error arrives as "'utf-8' codec can't decode byte 0xf3 in position 85: invalid continuation byte" and the real message is invisible. LC_ALL=C does not help — libpq on Windows uses the system locale, not env vars. To read the real error, catch UnicodeDecodeError and decode args[1], which holds the raw bytes:
  except UnicodeDecodeError as e: print(e.args[1].decode('latin-1'))
That turned an hour of guessing into one line: FATAL: la autentificacion password fallo para el usuario «root».

psql -c wraps MULTIPLE statements in one transaction, so `ALTER SYSTEM` inside a multi-statement -c fails with "cannot run inside a transaction block". Give each statement its own -c.

kagglehub needs NO Kaggle credentials for this dataset — confirmed on a fresh Windows machine with an empty cache and no ~/.kaggle/kaggle.json. The README prerequisite saying "a Kaggle account" is stricter than reality.

Parity check for any new machine: `dbt test` must report PASS=200 WARN=21 ERROR=0 TOTAL=221, and `dbt build` PASS=223 WARN=21 TOTAL=244 (244 = 23 models + 221 tests). Both verified on Windows 2026-12-06 (via the base-interpreter + PYTHONPATH command, per the Smart App Control note). The pre-reporting figures were 133/21/154 and 151/21/172.

An accepted_range bound must sit OUTSIDE the observed range, not near it. days_from_estimate first got -150 / 150 and failed on 15 genuine late orders (152-188 days, spread evenly — a real tail, not garbage). Widened to -200 / 250 and the reason written into the YAML description, because loosening a failing test is exactly what this project otherwise refuses to do — it is legitimate only when the test was wrong rather than the data.

Postgres connection details (non-obvious): container olist_ecommerce_project-postgres-1, user `root` (NOT postgres), database `olist-ecommerce` (contains a hyphen, so it needs quoting in SQL), schemas `raw` (ingested tables) and `analytics` (all dbt models). Start it with `docker compose up -d postgres` — the Codespace does not keep it running between sessions.

dbt docs in Codespaces: port forwarding is unreliable and repeatedly failed (both `dbt docs serve` and a plain python http.server). Use `dbt docs generate --static`, then DOWNLOAD target/static_index.html and open it locally in a real browser. Opening it inside VS Code renders a blank page because scripts are sandboxed there. Also note `dbt docs serve` throws a traceback on Ctrl+C — that is normal, not an error.

Power BI connectivity — decide before starting the dashboard
Postgres runs inside the Codespace; Power BI Desktop runs on a local Windows machine and cannot reach it. Three options: (1) run the same docker-compose stack locally with Docker Desktop — cleanest, keeps the live-warehouse-connection story intact; (2) forward port 5432 publicly from the Codespace — works but exposes a database to the internet; (3) export the marts to CSV/Parquet — simplest but loses the "BI tool connected to a warehouse" narrative.

Project description (for README, already drafted)

Short description:

End-to-end data pipeline and analytics project using the Brazilian E-Commerce (Olist) dataset — from raw ingestion to a dimensional model built with dbt, queried with SQL, and visualized in Power BI.

Full description:

This project simulates a real-world analytics engineering workflow using the Brazilian E-Commerce Public Dataset by Olist, which includes over 100,000 orders with information on customers, products, sellers, payments, reviews, and geolocation across Brazil.

The goal was to build a complete pipeline — from raw data ingestion to business-ready insights — while applying the same practices used in production data teams: containerized infrastructure, version-controlled transformations, data quality testing, and a clear separation between raw, staging, and analytics-ready layers.

Architecture:

Ingestion: Raw CSV files are loaded into a PostgreSQL database running in Docker, using a Python ingestion script.
Transformation: dbt is used to model the data through staging, intermediate, and mart layers, building a star schema (fact and dimension tables) optimized for analytical queries. Data quality tests (uniqueness, not-null, referential integrity) are included at each layer.
Analysis: Business questions are answered using SQL — including joins, CTEs, and window functions — directly on top of the dbt-built data marts.
Visualization: Key metrics and insights are presented in an interactive Power BI dashboard.

Tech stack: Docker, PostgreSQL, Python, dbt, SQL, Power BI

Portfolio talking points (for the README)

Findings from actually investigating test failures instead of silencing them. Keep the concrete numbers — they are what make these credible.

Anomaly investigation: 14 orders marked delivered with no approval timestamp
All 14 have payment records totalling R$1,954.60, so the approval event definitely happened and only the timestamp is missing. Conclusion: a source-system logging gap affecting 0.015% of 96,478 delivered orders, not a business-process problem.
Method point worth telling: review scores were considered as evidence and rejected. There is no causal path from "a timestamp failed to write" to "the customer liked the product", so review scores cannot discriminate between the hypotheses; payment records can.
Baseline discipline: those 14 orders average 4.36 review score, which only means something next to the 4.16 population average. NOTE that 4.16 / 59.2% is the DELIVERED-ORDERS baseline (n=96,361); across all 99,224 reviews it is 4.09 / 57.8%. Say "delivered orders" whenever quoting it, or a reviewer who recomputes on the full table will think the number is wrong. Their average was above baseline while their 5-star share (57.1%) was below it (59.2%) — metrics pointing in opposite directions is the signature of small-sample noise (n=14, SE about +/-0.37).

review_id is not a primary key: 789 duplicates
The same review_id appears on 2-3 different order_ids with the same score — one review covering several orders.
Real grain is (review_id, order_id), enforced with dbt_utils.unique_combination_of_columns.
Matters for business question 1: naively averaging review_score double-counts these rows.

Silent placeholder data: 4 products with weight 0 g
All bed_bath_table, identical 30x25 dimensions, and actually sold 8 times, so they are not unused rows.
A weight of 0 g is physically impossible, so it is placeholder data rather than a measurement — and not_null cannot see it. Fixed with nullif(product_weight_g, 0) in staging plus dbt_utils.accepted_range.
Deliberate contrast: 9 payments of R$0.00 (6 voucher, 3 not_defined) were kept as valid, because zero is unusual there but not impossible.

Silent row loss: an inner join dropped 623 products
dim_products originally inner-joined the category translation table, cutting 32,951 products to 32,328 and silently orphaning 1,627 fact rows.
Root cause: 610 source NULLs plus 13 products in two categories absent from the translation table (portateis_cozinha_e_preparadores_de_alimentos, pc_gamer).
Fixed with a left join and a three-argument coalesce falling back to the Portuguese name, then 'unknown category'. Verified 112,650/112,650 fact rows match.

Join fan-out prevented in dim_geolocation
19,015 distinct zip prefixes but 27,912 distinct (zip, city, state) combinations, because Brazilian city names appear with inconsistent accents and punctuation — zip 13318 alone has five spellings spanning two town names.
Collapsed to exactly one row per zip: avg() for coordinates, mode() within group for city and state. mode() picks the most frequent spelling; min() would have returned a different town entirely.

A dimension coverage gap caught by a test
A shipping_limit_date of 2020-04-09 fell one day past dim_date's upper bound, producing 2 null date keys. Found by a not_null test, not by inspection.

Testing practices worth explaining
unique belongs only on grain keys. Four early tests put unique on fact-table foreign keys, which asserts the opposite of a star schema (a product could only ever be sold once). Fact grains need composite tests instead.
Scoping separates "missing" from "not applicable": where: "order_status = 'delivered'" takes 1,783 null carrier dates down to 2, because an unavailable order was never handed to a carrier.
error_if thresholds turn known anomalies into regression guards ("8 is the baseline, alert if it exceeds 10"), which is a different statement from severity: warn ("never block, at any volume").
Beware hollow greens: a not_null test on a column that a coalesce already backfills always passes and asserts nothing. That test belongs upstream in staging.
Malformed test definitions fail silently. A data_tests: block written as a mapping instead of a list was discarded with no error and no warning — the tests simply did not exist. dbt ls --resource-type test --select <model> is the only way to confirm a test is real.

Design decisions to explain
dim_orders is a bridge dimension: no fact table joins another fact table, everything routes through it. This is what prevents row-duplication fan-out in Power BI, and it is visible in the lineage graph.
customer_id is unique per order while customer_unique_id identifies the person. The grain choice is deliberate and documented because it affects all repeat-customer analysis.
dim_date has no upstream source because it is generated with dbt_utils.date_spine — expected for a date dimension, but worth being ready to explain.
The 21 remaining test warnings are documented source-data gaps, each investigated, not thresholds set to make red disappear. Each one now carries its explanation in the YAML description, so it renders into the dbt docs site rather than living only here.

Final test suite: 221 tests across 23 models — 200 pass, 21 documented warnings, 0 errors.

Style / preference notes
The user prefers honest, calibrated explanations (neither optimistic nor pessimistic), with step-by-step reasoning before the final answer.
Explain the "why" behind design decisions, not just the "what".
Priority: finish this project and the Call Center Analytics project (PwC/Forage) by August, with good GitHub documentation, before adding a third project.
Collaboration split: this project is meant to be ~80% the user's own hands-on work, ~20% Claude. Default to guiding (questions, concept explanations, pointing at what to look up) rather than writing implementation code (Python, SQL, dbt, Dockerfiles, compose files) — the user wants to learn this material, not just have it built. Only write code directly when explicitly asked to. Documentation/config housekeeping (like this file) is fair game to just do.