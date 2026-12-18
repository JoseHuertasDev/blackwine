# BlackWine Telemetry Worker

Cloudflare Worker and D1 backend for BlackWine anonymous session telemetry (`POST /v1/session`) and agent-ready crash/performance query endpoints (`/v1/admin/*`).

## Privacy guarantees

- No IP addresses are read or stored by the Worker.
- No `User-Agent` or user/account identifiers are stored.
- Observability / Request Logs MUST stay OFF (`[observability] enabled = false` in `wrangler.toml`) so Cloudflare does not retain client IP addresses in Worker invocation logs.
- Source builds compiled without `BLACKWINE_TELEMETRY_URL` do not transmit telemetry.

## Endpoints

| Route | Auth | Purpose |
| ----- | ---- | ------- |
| `GET /health` | Public | Liveness check (`{"ok":true}`) |
| `POST /v1/session` | Public (`<= 128 KiB`) | Ingests one anonymized session JSON payload (`201 {"id": ...}`) |
| `GET /v1/admin/crashes` | `ADMIN_TOKEN` | Aggregated non-`cleanExit` crash signatures (`?limit=50&game=&mullion_commit=&chip=`) |
| `GET /v1/admin/perf` | `ADMIN_TOKEN` | Aggregated FPS / frame-time stats (`?limit=50&game=&chip=&mullion_commit=`) |
| `GET /v1/admin/sessions/:id` | `ADMIN_TOKEN` | Full stored session row and parsed `payload` JSON |

Authentication for `/v1/admin/*` requires `ADMIN_TOKEN` (`>= 24` characters) set as a Worker secret. Requests may authenticate with either `Authorization: Bearer <token>` or HTTP Basic auth (any username, `<token>` as password).

## Cloudflare Setup (Wrangler or Dashboard)

### 1. Create the D1 database and apply `schema.sql`

```bash
cd server/telemetry
npx wrangler d1 create blackwine-telemetry
# Copy the printed database_id into wrangler.toml
npx wrangler d1 execute blackwine-telemetry --remote --file=schema.sql
```

If using the Cloudflare Dashboard D1 Console instead, paste the contents of `schema.sql` and click Execute.

### 2. Set the admin token secret

```bash
openssl rand -hex 24
npx wrangler secret put ADMIN_TOKEN
```

Keep the generated token in your password manager / agent environment; never commit it to git.

### 3. Deploy and verify Observability is OFF

```bash
npx wrangler deploy
```

In the Cloudflare Dashboard, open Workers & Pages -> `blackwine-telemetry` -> Settings -> Observability and ensure Worker Logs / Request Logs remain Disabled so IP addresses are never logged.

### 4. Rate limiting (recommended)

In Cloudflare Security -> WAF -> Rate limiting rules, add a rule on `POST /v1/session` (for example 30 requests/minute per IP) and `/v1/admin/*` (for example 20 requests/minute per IP).

## Local Development & Tests

Run the unit test suite (works on Node 20 via `python3` `sqlite3` bridge and Node 22+ via `node:sqlite`):

```bash
node --test server/telemetry/worker.test.mjs
```

Run a local HTTP server on `http://127.0.0.1:8787`:

```bash
ADMIN_TOKEN=$(openssl rand -hex 24) node server/telemetry/dev.mjs /tmp/blackwine-telemetry.db
```

Quick smoke checks:

```bash
curl -s http://127.0.0.1:8787/health
curl -i -X POST http://127.0.0.1:8787/v1/session \
  -H 'Content-Type: application/json' \
  -d '{"schemaVersion":1,"hardware":{"chip":"Apple M4 Max","ramGb":36,"macosVersion":"27.2.1"},"app":{"nameNormalized":"GravityMark","kind":"game"},"outcome":{"status":"cleanExit"}}'
curl -s -H "Authorization: Bearer $ADMIN_TOKEN" http://127.0.0.1:8787/v1/admin/crashes
curl -s -H "Authorization: Bearer $ADMIN_TOKEN" http://127.0.0.1:8787/v1/admin/perf
```
