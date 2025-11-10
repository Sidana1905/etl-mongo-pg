-- Ensure schemas exist
CREATE SCHEMA IF NOT EXISTS control;
CREATE SCHEMA IF NOT EXISTS dq;
CREATE SCHEMA IF NOT EXISTS staging;
CREATE SCHEMA IF NOT EXISTS dim;
CREATE SCHEMA IF NOT EXISTS fact;

-- Watermark table (queried as: SELECT last_watermark FROM etl_control WHERE pipeline_name=?)
CREATE TABLE IF NOT EXISTS etl_control (
  pipeline_name   TEXT PRIMARY KEY,
  last_watermark  TIMESTAMPTZ NOT NULL DEFAULT '1970-01-01'::timestamptz
);

-- Job runs (add missing columns if table already exists)
CREATE TABLE IF NOT EXISTS control.job_runs (
  job_run_id      BIGSERIAL PRIMARY KEY,
  job_name        TEXT NOT NULL,
  started_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  finished_at     TIMESTAMPTZ,
  status          TEXT NOT NULL DEFAULT 'running',
  params          JSONB,
  rows_extracted  BIGINT DEFAULT 0,
  rows_loaded     BIGINT DEFAULT 0
);

ALTER TABLE control.job_runs
  ADD COLUMN IF NOT EXISTS finished_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS status TEXT NOT NULL DEFAULT 'running',
  ADD COLUMN IF NOT EXISTS params JSONB,
  ADD COLUMN IF NOT EXISTS rows_extracted BIGINT DEFAULT 0,
  ADD COLUMN IF NOT EXISTS rows_loaded BIGINT DEFAULT 0;

-- Step runs (used by orchestrator for per-chunk logging)
CREATE TABLE IF NOT EXISTS control.step_runs (
  step_run_id   BIGSERIAL PRIMARY KEY,
  job_run_id    BIGINT REFERENCES control.job_runs(job_run_id),
  entity        TEXT NOT NULL,
  step          TEXT NOT NULL,
  chunk_seq     BIGINT NOT NULL,
  started_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  finished_at   TIMESTAMPTZ,
  status        TEXT NOT NULL DEFAULT 'running',
  input_count   BIGINT DEFAULT 0,
  output_count  BIGINT DEFAULT 0,
  notes         TEXT
);

ALTER TABLE control.step_runs
  ADD COLUMN IF NOT EXISTS finished_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS status TEXT NOT NULL DEFAULT 'running',
  ADD COLUMN IF NOT EXISTS input_count BIGINT DEFAULT 0,
  ADD COLUMN IF NOT EXISTS output_count BIGINT DEFAULT 0,
  ADD COLUMN IF NOT EXISTS notes TEXT;

-- Checkpoints (orchestrator resumes by last_id per chunk)
CREATE TABLE IF NOT EXISTS control.checkpoints (
  entity     TEXT NOT NULL,
  job_run_id BIGINT NOT NULL,
  chunk_seq  BIGINT NOT NULL,
  last_id    TEXT,
  PRIMARY KEY(entity, job_run_id, chunk_seq)
);

-- Quarantine table for DQ
CREATE TABLE IF NOT EXISTS dq.quarantine (
  id             BIGSERIAL PRIMARY KEY,
  job_name       TEXT NOT NULL,
  entity         TEXT NOT NULL,
  step           TEXT NOT NULL,
  reason         TEXT NOT NULL,
  payload        JSONB NOT NULL,
  quarantined_at TIMESTAMPTZ DEFAULT now()
);

-- Staging tables used by COPY
CREATE TABLE IF NOT EXISTS staging.customer_upserts (
  customer_nk TEXT, name TEXT, country TEXT, email_hash TEXT
);
CREATE TABLE IF NOT EXISTS staging.order_upserts (
  order_id TEXT, customer_nk TEXT, amount_minor BIGINT, currency TEXT, placed_at TIMESTAMPTZ
);
