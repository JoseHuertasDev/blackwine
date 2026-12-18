// Local Cloudflare D1 shim for tests and dev.mjs.
// Uses node:sqlite when available (Node 22+) and falls back to python3's built-in sqlite3 module on Node 20.
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";

const SCHEMA_SQL = readFileSync(new URL("./schema.sql", import.meta.url), "utf8");
const require = createRequire(import.meta.url);

function loadNodeSqlite() {
  try {
    return require("node:sqlite");
  } catch {
    return null;
  }
}

const PY_BRIDGE = `
import json, sqlite3, sys

req = json.load(sys.stdin)
conn = sqlite3.connect(req["dbPath"])
conn.execute("PRAGMA busy_timeout = 5000")
mode = req["mode"]

if mode == "exec":
    conn.executescript(req["sql"])
    conn.commit()
    print(json.dumps({"success": True}))
elif mode == "run":
    cur = conn.execute(req["sql"], req.get("params") or [])
    conn.commit()
    changes = cur.rowcount if cur.rowcount is not None and cur.rowcount >= 0 else 0
    last_id = cur.lastrowid if cur.lastrowid is not None else 0
    print(json.dumps({"success": True, "meta": {"changes": changes, "last_row_id": last_id}}))
elif mode == "all":
    cur = conn.execute(req["sql"], req.get("params") or [])
    cols = [d[0] for d in (cur.description or [])]
    rows = [dict(zip(cols, row)) for row in cur.fetchall()]
    print(json.dumps({"success": True, "results": rows}))
else:
    raise ValueError("unknown mode: " + str(mode))
conn.close()
`;

function createPythonBridgeD1(file) {
  let tempDir = null;
  let dbPath = file;
  if (!file || file === ":memory:") {
    tempDir = mkdtempSync(join(tmpdir(), "blackwine-d1-"));
    dbPath = join(tempDir, "telemetry.sqlite");
  }

  const callPython = (mode, sql, params = []) => {
    const out = execFileSync(process.env.PYTHON3 || "python3", ["-c", PY_BRIDGE], {
      input: JSON.stringify({ dbPath, mode, sql, params }),
      encoding: "utf8",
      maxBuffer: 16 * 1024 * 1024,
    });
    return JSON.parse(out);
  };

  callPython("exec", `PRAGMA journal_mode = WAL;\n${SCHEMA_SQL}`);

  const cleanup = () => {
    if (tempDir) {
      try {
        rmSync(tempDir, { recursive: true, force: true });
      } catch {}
      tempDir = null;
    }
  };
  if (tempDir) {
    process.once("exit", cleanup);
  }

  return {
    dbPath,
    close: cleanup,
    exec(sql) {
      return callPython("exec", sql);
    },
    prepare(sql) {
      let values = [];
      const statement = {
        bind(...v) {
          values = v.map((item) => (item === undefined ? null : item));
          return statement;
        },
        async run() {
          return callPython("run", sql, values);
        },
        async all() {
          return callPython("all", sql, values);
        },
        async first(colName) {
          const { results } = callPython("all", sql, values);
          if (!results.length) return null;
          if (colName !== undefined) {
            return Object.prototype.hasOwnProperty.call(results[0], colName) ? results[0][colName] : null;
          }
          return results[0];
        },
      };
      return statement;
    },
  };
}

function createNodeSqliteD1(DatabaseSync, file) {
  const db = new DatabaseSync(file || ":memory:");
  db.exec(SCHEMA_SQL);

  return {
    sqlite: db,
    close() {
      db.close();
    },
    exec(sql) {
      db.exec(sql);
      return { success: true };
    },
    prepare(sql) {
      let values = [];
      const statement = {
        bind(...v) {
          values = v.map((item) => (item === undefined ? null : item));
          return statement;
        },
        async run() {
          const r = db.prepare(sql).run(...values);
          return {
            success: true,
            meta: { changes: Number(r.changes), last_row_id: Number(r.lastInsertRowid) },
          };
        },
        async all() {
          const rows = db.prepare(sql).all(...values).map((row) => ({ ...row }));
          return { success: true, results: rows };
        },
        async first(colName) {
          const row = db.prepare(sql).get(...values);
          if (!row) return null;
          const copy = { ...row };
          if (colName !== undefined) {
            return Object.prototype.hasOwnProperty.call(copy, colName) ? copy[colName] : null;
          }
          return copy;
        },
      };
      return statement;
    },
  };
}

export function localD1(file = ":memory:") {
  const nodeSqlite = loadNodeSqlite();
  if (nodeSqlite && typeof nodeSqlite.DatabaseSync === "function") {
    return createNodeSqliteD1(nodeSqlite.DatabaseSync, file);
  }
  return createPythonBridgeD1(file);
}
