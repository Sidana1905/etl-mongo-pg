// src/orchestrator.js
import 'dotenv/config';
import pg from 'pg';
import crypto from 'crypto';
import { extractChunk } from './extract/orders.js';   // chunked extractor (uses updatedAt + _id)
import { copyToTable } from './lib/copy.js';          // COPY helper (streams CSV to Postgres)

// ---------- Pipeline constants ----------
const JOB = 'mongo_to_postgres_orders';
const ENTITY = 'orders';
const CHUNK_SIZE = Number(process.env.CHUNK_SIZE || 5000);

// ---------- PG pool ----------
const pool = new pg.Pool({
  host: process.env.PGHOST,
  port: Number(process.env.PGPORT),
  database: process.env.PGDATABASE,
  user: process.env.PGUSER,
  password: process.env.PGPASSWORD,
  ssl: /true/i.test(process.env.PGSSL || '') ? { rejectUnauthorized: false } : false
});

// ---------- Helpers ----------
const zeroDecimal = new Set(['JPY', 'KRW', 'VND']);
function toMinor(amount, currency) {
  const f = zeroDecimal.has((currency || 'USD').toUpperCase()) ? 1 : 100;
  return Math.round(Number(amount || 0) * f);
}

function hashEmail(email) {
  return email
    ? crypto.createHash('sha256').update(String(email).toLowerCase()).digest('hex')
    : null;
}

function validateOrder(o) {
  if (!o.customerId) return 'Missing customerId';
  if (o.amount == null) return 'Missing amount';
  if (Number.isNaN(Number(o.amount))) return 'Amount is NaN';
  if (!o.updatedAt) return 'Missing updatedAt';
  return null;
}

async function getWatermark(client) {
  const { rows } = await client.query(
    'SELECT last_watermark FROM etl_control WHERE pipeline_name=$1',
    [JOB]
  );
  return rows[0]?.last_watermark || new Date(0);
}

async function setWatermark(client, ts) {
  await client.query(
    `INSERT INTO etl_control(pipeline_name,last_watermark)
     VALUES ($1,$2)
     ON CONFLICT (pipeline_name) DO UPDATE SET last_watermark=EXCLUDED.last_watermark`,
    [JOB, ts]
  );
}

// ---------- Control / logging / checkpoints ----------
async function startJob(client, params) {
  const { rows } = await client.query(
    'INSERT INTO control.job_runs(job_name, params) VALUES ($1,$2) RETURNING job_run_id',
    [JOB, params || {}]
  );
  return rows[0].job_run_id;
}

async function finishJob(client, id, status, extracted, loaded) {
  await client.query(
    `UPDATE control.job_runs
       SET status=$2, finished_at=now(), rows_extracted=$3, rows_loaded=$4
     WHERE job_run_id=$1`,
    [id, status, extracted || 0, loaded || 0]
  );
}

async function recordStep(client, jobId, step, chunkSeq, status, inputCount, outputCount, notes) {
  await client.query(
    `INSERT INTO control.step_runs(job_run_id, entity, step, chunk_seq, status, input_count, output_count, notes, finished_at)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8, now())`,
    [jobId, ENTITY, step, chunkSeq, status, inputCount || 0, outputCount || 0, notes || null]
  );
}

async function saveCheckpoint(client, jobId, chunkSeq, lastId) {
  await client.query(
    `INSERT INTO control.checkpoints(entity, job_run_id, chunk_seq, last_id)
     VALUES ($1,$2,$3,$4)
     ON CONFLICT (entity, job_run_id, chunk_seq) DO UPDATE SET last_id=EXCLUDED.last_id`,
    [ENTITY, jobId, chunkSeq, lastId || null]
  );
}

async function quarantine(client, reason, payload) {
  await client.query(
    'INSERT INTO dq.quarantine(job_name, entity, step, reason, payload) VALUES ($1,$2,$3,$4,$5)',
    [JOB, ENTITY, 'transform', reason, payload]
  );
}

// ---------- CSV helpers for COPY ----------
const csvQ = (v) => (v == null ? '' : String(v).replaceAll('\n', ' ').replaceAll(',', ' '));
const custCsv = (r) => `${csvQ(r.customer_nk)},${csvQ(r.name)},${csvQ(r.country)},${csvQ(r.email_hash)}\n`;
const orderCsv = (r) =>
  `${csvQ(r.order_id)},${csvQ(r.customer_nk)},${r.amount_minor},${csvQ(r.currency)},${r.placed_at.toISOString()}\n`;

// ---------- Main run ----------
async function run() {
  const client = await pool.connect();
  const params = { runAt: new Date().toISOString(), chunkSize: CHUNK_SIZE };
  const jobId = await startJob(client, params);

  let extracted = 0;
  let loaded = 0;

  try {
    const sinceTs = await getWatermark(client);
    console.log(`ETL started for ${JOB}. Watermark: ${sinceTs.toISOString()}`);

    let lastId = null;
    let chunk = 0;
    let maxSeen = sinceTs;

    while (true) {
      // -------- Extract chunk from Mongo --------
      const { docs, checkpointId, maxUpdated } = await extractChunk({
        sinceTs,
        chunkSize: CHUNK_SIZE,
        lastId
      });
      if (!docs.length) break;

      extracted += docs.length;

      // -------- Transform -> stage arrays --------
      const custStage = [];
      const orderStage = [];

      for (const o of docs) {
        const err = validateOrder(o);
        if (err) { await quarantine(client, err, o); continue; }

        const nk = String(o.customerId);
        custStage.push({
          customer_nk: nk,
          name: o.customer?.name || null,
          country: o.customer?.country || null,
          email_hash: hashEmail(o.customer?.email || null)
        });

        orderStage.push({
          order_id: String(o._id),
          customer_nk: nk,
          amount_minor: toMinor(o.amount, o.currency || 'USD'),
          currency: o.currency || 'USD',
          placed_at: o.placedAt ? new Date(o.placedAt) : new Date()
        });
      }

      // -------- LOAD via COPY → MERGE (transaction per chunk) --------
      await client.query('BEGIN');
      try {
        // 1) Truncate staging for this chunk
        await client.query('TRUNCATE TABLE staging.customer_upserts');
        await client.query('TRUNCATE TABLE staging.order_upserts');

        // 2) COPY customers
        const nCust = await copyToTable(client, 'staging.customer_upserts', custStage, custCsv);

        // 3) MERGE customers (SCD1)
        await client.query('SELECT dim.merge_customer_scd1()');

        // 4) COPY orders
        const nOrd = await copyToTable(client, 'staging.order_upserts', orderStage, orderCsv);

        // 5) MERGE orders
        await client.query('SELECT fact.merge_orders()');

        await client.query('COMMIT');

        loaded += (nCust + nOrd);
        chunk++;

        // Step log + checkpoint
        await recordStep(
          client, jobId, 'load', chunk, 'success', docs.length, (nCust + nOrd),
          `checkpoint=${checkpointId}; cust=${nCust}; ord=${nOrd}`
        );
        await saveCheckpoint(client, jobId, chunk, checkpointId);

        if (maxUpdated && maxUpdated > maxSeen) maxSeen = maxUpdated;
        lastId = checkpointId;
      } catch (e) {
        await client.query('ROLLBACK');
        await recordStep(client, jobId, 'load', chunk + 1, 'failed', docs.length, 0, String(e?.message || e));
        throw e;
      }
    }

    // Advance watermark only after all chunks succeed
    await setWatermark(client, maxSeen);
    await finishJob(client, jobId, 'success', extracted, loaded);
    console.log(`✅ Completed. Extracted ${extracted}, loaded ${loaded}. New watermark: ${maxSeen.toISOString()}`);
  } catch (e) {
    await finishJob(client, jobId, 'failed', extracted, loaded);
    console.error('ETL failed:', e);
    process.exitCode = 1;
  } finally {
    client.release();
    await pool.end();
  }
}

// CLI entry
if (process.argv[1]?.includes('orchestrator.js')) {
  run();
}

export default run;
