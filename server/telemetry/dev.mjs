// Local HTTP dev server wrapping worker.js + localD1 on 127.0.0.1:8787.
//
// Usage:
//   ADMIN_TOKEN=$(openssl rand -hex 24) node server/telemetry/dev.mjs [db-file]
//
// Point a local build of BlackWine at:
//   BLACKWINE_TELEMETRY_URL=http://127.0.0.1:8787

import { createServer } from "node:http";
import worker from "./worker.js";
import { localD1 } from "./local-d1.mjs";

const dbPath = process.argv[2] || ":memory:";
const port = Number(process.env.PORT || 8787);
const env = {
  DB: localD1(dbPath),
  ADMIN_TOKEN: process.env.ADMIN_TOKEN || "",
};

const server = createServer(async (req, res) => {
  try {
    const chunks = [];
    for await (const chunk of req) {
      chunks.push(chunk);
    }
    const body = chunks.length ? Buffer.concat(chunks) : undefined;
    const request = new Request(`http://127.0.0.1:${port}${req.url || "/"}`, {
      method: req.method,
      headers: req.headers,
      body: ["GET", "HEAD"].includes(req.method) ? undefined : body,
    });

    const response = await worker.fetch(request, env);
    res.writeHead(response.status, Object.fromEntries(response.headers.entries()));
    res.end(Buffer.from(await response.arrayBuffer()));
    console.log(`${req.method} ${req.url} -> ${response.status}`);
  } catch (err) {
    console.error(err);
    res.writeHead(500, { "Content-Type": "application/json; charset=utf-8" });
    res.end(JSON.stringify({ error: "server error" }));
  }
});

server.listen(port, "127.0.0.1", () => {
  console.log(`BlackWine telemetry worker listening on http://127.0.0.1:${port} (db: ${dbPath})`);
});

const shutdown = () => {
  server.close(() => {
    env.DB.close();
    process.exit(0);
  });
};
process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);
