db = db.getSiblingDB("appdb");

db.orders.insertMany([
  {
    customerId: "CUST001",
    customer: { name: "Alice", email: "alice@example.com", country: "US" },
    amount: 120.5,
    currency: "USD",
    items: [{ sku: "A1", qty: 1 }],
    placedAt: new Date("2025-11-06T09:00:00Z"),
    updatedAt: new Date("2025-11-06T09:00:00Z")
  },
  {
    customerId: "CUST002",
    customer: { name: "Ravi", email: "ravi@example.com", country: "IN" },
    amount: 3000,
    currency: "INR",
    items: [{ sku: "I9", qty: 3 }],
    placedAt: new Date("2025-11-06T11:00:00Z"),
    updatedAt: new Date("2025-11-06T11:00:00Z")
  }
]);

print("✅ Mongo seed data inserted successfully.");
