// src/extract/orders.js
import { MongoClient, ObjectId } from 'mongodb';
import 'dotenv/config';

const mongo = new MongoClient(process.env.MONGO_URI);
let db;

export async function getDb() {
  if (!db) {
    await mongo.connect();
    db = mongo.db(process.env.MONGO_DB || 'appdb');
  }
  return db;
}

/**
 * Extract a chunk of Mongo orders newer than sinceTs, sorted by _id.
 * If lastId is provided, continues from there.
 */
export async function extractChunk({ sinceTs, chunkSize, lastId }) {
  const coll = (await getDb()).collection('orders');
  const filter = { updatedAt: { $gt: new Date(sinceTs) } };
  if (lastId) filter._id = { $gt: new ObjectId(lastId) };

  const docs = await coll.find(filter).sort({ _id: 1 }).limit(chunkSize).toArray();

  const checkpointId = docs.length ? String(docs[docs.length - 1]._id) : lastId;
  const maxUpdated = docs.reduce(
    (m, d) => (d.updatedAt && d.updatedAt > m ? d.updatedAt : m),
    new Date(sinceTs)
  );

  return { docs, checkpointId, maxUpdated };
}
