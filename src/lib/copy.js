import { from as copyFrom } from 'pg-copy-streams';
import { Readable } from 'stream';

export async function copyToTable(pgClient, table, rows, toCsvLine) {
  if (!rows.length) return 0;
  const stream = pgClient.query(copyFrom(`COPY ${table} FROM STDIN WITH (FORMAT csv)`));
  const src = Readable.from(rows.map(toCsvLine));
  await new Promise((resolve, reject) => {
    src.pipe(stream).on('finish', resolve).on('error', reject);
  });
  return rows.length;
}
