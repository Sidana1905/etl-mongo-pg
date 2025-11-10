-- Schemas
CREATE SCHEMA IF NOT EXISTS dim;
CREATE SCHEMA IF NOT EXISTS fact;

-- Control (for watermarks)
CREATE TABLE IF NOT EXISTS etl_control (
  pipeline_name   TEXT PRIMARY KEY,
  last_watermark  TIMESTAMPTZ
);

-- Dimension: customer
CREATE TABLE IF NOT EXISTS dim.customer (
  customer_id   SERIAL PRIMARY KEY,
  customer_nk   TEXT UNIQUE NOT NULL,
  name          TEXT,
  country       TEXT,
  email_hash    TEXT
);

-- Fact: orders (non-reserved name so no quoting needed)
CREATE TABLE IF NOT EXISTS fact.orders (
  order_id      TEXT PRIMARY KEY,           -- Mongo _id as string
  customer_id   INT NOT NULL REFERENCES dim.customer(customer_id),
  amount_minor  BIGINT NOT NULL,
  currency      TEXT NOT NULL,
  placed_at     TIMESTAMPTZ NOT NULL
);
-- Schemas
CREATE SCHEMA IF NOT EXISTS control;
CREATE SCHEMA IF NOT EXISTS dq;

-- Quarantine table for rejected rows
CREATE TABLE IF NOT EXISTS dq.quarantine (
  id              BIGSERIAL PRIMARY KEY,
  job_name        TEXT NOT NULL,
  entity          TEXT NOT NULL,
  step            TEXT NOT NULL,       -- extract | transform | load
  reason          TEXT NOT NULL,
  payload         JSONB NOT NULL,
  quarantined_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Lightweight job log (optional but handy)
CREATE TABLE IF NOT EXISTS control.job_runs (
  job_run_id      BIGSERIAL PRIMARY KEY,
  job_name        TEXT NOT NULL,
  started_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  finished_at     TIMESTAMPTZ,
  status          TEXT NOT NULL DEFAULT 'running',
  rows_extracted  BIGINT DEFAULT 0,
  rows_loaded     BIGINT DEFAULT 0
);
-- Staging schema
CREATE SCHEMA IF NOT EXISTS staging;

-- Staging for customers (truncate per run/chunk)
CREATE TABLE IF NOT EXISTS staging.customer_upserts (
  customer_nk   TEXT,
  name          TEXT,
  country       TEXT,
  email_hash    TEXT
);

-- Staging for orders
CREATE TABLE IF NOT EXISTS staging.order_upserts (
  order_id      TEXT,
  customer_nk   TEXT,
  amount_minor  BIGINT,
  currency      TEXT,
  placed_at     TIMESTAMPTZ
);

-- Merge: SCD1-style upsert into dim.customer
CREATE OR REPLACE FUNCTION dim.merge_customer_scd1() RETURNS VOID AS $$
BEGIN
  INSERT INTO dim.customer(customer_nk, name, country, email_hash)
  SELECT customer_nk, name, country, email_hash
  FROM staging.customer_upserts
  ON CONFLICT (customer_nk)
  DO UPDATE SET
    name       = EXCLUDED.name,
    country    = EXCLUDED.country,
    email_hash = EXCLUDED.email_hash;
END; $$ LANGUAGE plpgsql;

-- Merge: upsert facts by natural key order_id
CREATE OR REPLACE FUNCTION fact.merge_orders() RETURNS VOID AS $$
BEGIN
  WITH resolved AS (
    SELECT
      s.order_id,
      d.customer_id,
      s.amount_minor,
      s.currency,
      s.placed_at
    FROM staging.order_upserts s
    JOIN dim.customer d ON d.customer_nk = s.customer_nk
  )
  INSERT INTO fact.orders(order_id, customer_id, amount_minor, currency, placed_at)
  SELECT order_id, customer_id, amount_minor, currency, placed_at
  FROM resolved
  ON CONFLICT (order_id)
  DO UPDATE SET
    customer_id  = EXCLUDED.customer_id,
    amount_minor = EXCLUDED.amount_minor,
    currency     = EXCLUDED.currency,
    placed_at    = EXCLUDED.placed_at;
END; $$ LANGUAGE plpgsql;
