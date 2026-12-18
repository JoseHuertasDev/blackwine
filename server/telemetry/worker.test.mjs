// Run: node --test server/telemetry/worker.test.mjs
import test from "node:test";
import assert from "node:assert/strict";
import worker, { MAX_PAYLOAD_BYTES } from "./worker.js";
import { localD1 } from "./local-d1.mjs";

const TOKEN = "bw-admin-token-0123456789abcdef";

function setup(t) {
  const db = localD1();
  if (t) t.after(() => db.close());
  return { DB: db, ADMIN_TOKEN: TOKEN };
}

function makePayload(overrides = {}) {
  return {
    schemaVersion: 1,
    sessionId: "sess-" + Math.random().toString(16).slice(2, 10),
    appVersion: "1.0.0",
    versions: {
      wineCommit: "ec6a99c1b76c025372f6321f9eafa5351c6f442a",
      fexCommit: "c2e74d8290c9ac02ad54b53dc01737779a4bcb2b",
      mullionCommit: "76d7604185ace38baff1b9de8768cc0ae7c737f6",
    },
    hardware: {
      chip: "Apple M4 Max",
      ramGb: 36,
      macosVersion: "27.2.1",
      displayHz: 120,
    },
    app: {
      nameNormalized: "Spider-Man Remastered",
      kind: "game",
      peArch: "x64",
    },
    outcome: {
      status: "cleanExit",
      durationSec: 1842.5,
      crashSignature: null,
      exceptionCode: null,
      missingModule: null,
    },
    metrics: {
      fpsAvg: 74.5,
      fpsP1: 52.0,
      p95Ms: 16.4,
      stutters50ms: 3,
      framesTotal: 137200,
      psoCompiles: 148,
      peakRamMb: 11420,
      metalApi: "metal4",
      metalfx: true,
      framegen: false,
      width: 2560,
      height: 1440,
    },
    conditions: {
      thermalPeak: "nominal",
      lowPowerMode: false,
      pluggedIn: true,
    },
    settings: {
      profile: "balanced",
    },
    ...overrides,
  };
}

function postSession(env, body, headers = { "Content-Type": "application/json" }) {
  return worker.fetch(
    new Request("https://telemetry.blackwine.invalid/v1/session", {
      method: "POST",
      headers,
      body: typeof body === "string" ? body : JSON.stringify(body),
    }),
    env
  );
}

function api(env, path, { method = "GET", token = TOKEN, headers = {} } = {}) {
  const mergedHeaders = { ...headers };
  if (token !== null && !("Authorization" in mergedHeaders)) {
    mergedHeaders.Authorization = `Bearer ${token}`;
  }
  return worker.fetch(
    new Request(`https://telemetry.blackwine.invalid${path}`, {
      method,
      headers: mergedHeaders,
    }),
    env
  );
}

test("GET /health returns 200 {ok:true} and rejects non-GET/HEAD", async (t) => {
  const env = setup(t);
  const res = await worker.fetch(new Request("https://telemetry.blackwine.invalid/health"), env);
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { ok: true });

  const head = await worker.fetch(new Request("https://telemetry.blackwine.invalid/health", { method: "HEAD" }), env);
  assert.equal(head.status, 200);

  const post = await worker.fetch(new Request("https://telemetry.blackwine.invalid/health", { method: "POST" }), env);
  assert.equal(post.status, 405);
});

test("POST /v1/session ingests valid full & minimal payloads and strips network metadata", async (t) => {
  const env = setup(t);
  const full = makePayload({ sessionId: "sess-full-1" });
  const r1 = await postSession(env, full, {
    "Content-Type": "application/json",
    "CF-Connecting-IP": "203.0.113.42",
    "X-Forwarded-For": "203.0.113.42",
    "User-Agent": "BlackWine/1.0.0",
  });
  assert.equal(r1.status, 201);
  const j1 = await r1.json();
  assert.equal(j1.id, 1);

  const minimal = {
    schemaVersion: 1,
    hardware: { chip: "Apple M1" },
    app: { nameNormalized: "7-Zip" },
    outcome: { status: "cleanExit" },
  };
  const r2 = await postSession(env, minimal);
  assert.equal(r2.status, 201);
  const j2 = await r2.json();
  assert.equal(j2.id, 2);

  const { results } = await env.DB.prepare("SELECT * FROM sessions ORDER BY id").all();
  assert.equal(results.length, 2);
  assert.equal(results[0].session_id, "sess-full-1");
  assert.equal(results[0].chip, "Apple M4 Max");
  assert.equal(results[0].ram_gb, 36);
  assert.equal(results[0].game_name, "Spider-Man Remastered");
  assert.equal(results[0].fps_avg, 74.5);
  assert.equal(results[0].metalfx, 1);
  assert.equal(results[0].framegen, 0);
  assert.equal(results[0].low_power_mode, 0);
  assert.equal(results[0].plugged_in, 1);
  assert.ok(!results[0].payload_json.includes("203.0.113.42"));
  assert.ok(!results[0].payload_json.includes("User-Agent"));
  assert.equal(results[1].game_name, "7-Zip");
  assert.equal(results[1].ram_gb, 0);
  assert.equal(results[1].app_kind, "unknown");
});

test("POST /v1/session rejects invalid JSON, missing required fields, wrong methods, and >128KB payloads", async (t) => {
  const env = setup(t);

  assert.equal((await postSession(env, "{broken json")).status, 400);
  assert.equal((await postSession(env, "[1,2,3]")).status, 400);
  assert.equal((await postSession(env, "null")).status, 400);

  const missingCases = [
    { hardware: { chip: "M1" }, app: { nameNormalized: "G" }, outcome: { status: "cleanExit" } },
    { schemaVersion: 0, hardware: { chip: "M1" }, app: { nameNormalized: "G" }, outcome: { status: "cleanExit" } },
    { schemaVersion: "1", hardware: { chip: "M1" }, app: { nameNormalized: "G" }, outcome: { status: "cleanExit" } },
    { schemaVersion: 1, hardware: { chip: "   " }, app: { nameNormalized: "G" }, outcome: { status: "cleanExit" } },
    { schemaVersion: 1, hardware: { chip: "M1" }, app: {}, outcome: { status: "cleanExit" } },
    { schemaVersion: 1, hardware: { chip: "M1" }, app: { nameNormalized: "G" }, outcome: {} },
  ];
  for (const payload of missingCases) {
    assert.equal((await postSession(env, payload)).status, 400, JSON.stringify(payload));
  }

  // >128KB rejected with 413 both by body size and by Content-Length header
  const oversized = JSON.stringify(makePayload({ note: "x".repeat(MAX_PAYLOAD_BYTES + 100) }));
  assert.ok(oversized.length > MAX_PAYLOAD_BYTES);
  assert.equal((await postSession(env, oversized)).status, 413);
  assert.equal(
    (await postSession(env, JSON.stringify(makePayload()), {
      "Content-Type": "application/json",
      "Content-Length": String(MAX_PAYLOAD_BYTES + 1),
    })).status,
    413
  );

  // Exact boundary (<= 131072 bytes) succeeds
  const base = makePayload({ pad: "" });
  const overhead = Buffer.byteLength(JSON.stringify(base), "utf8");
  const exact = makePayload({ pad: "a".repeat(MAX_PAYLOAD_BYTES - overhead) });
  const exactJson = JSON.stringify(exact);
  assert.equal(Buffer.byteLength(exactJson, "utf8"), MAX_PAYLOAD_BYTES);
  assert.equal((await postSession(env, exactJson)).status, 201);

  assert.equal((await api(env, "/v1/session", { method: "GET", token: null })).status, 405);
});

test("Admin auth requires >=24 char ADMIN_TOKEN (503) and accepts Bearer or Basic (401 on failure)", async (t) => {
  const env = setup(t);
  await postSession(env, makePayload());

  // Missing or short ADMIN_TOKEN -> 503
  assert.equal((await api({ DB: env.DB }, "/v1/admin/crashes")).status, 503);
  assert.equal((await api({ DB: env.DB, ADMIN_TOKEN: "short-token-23-chars---" }, "/v1/admin/crashes")).status, 503);
  assert.equal((await api({ DB: env.DB }, "/v1/admin/perf")).status, 503);
  assert.equal((await api({ DB: env.DB }, "/v1/admin/sessions/1")).status, 503);

  // Missing / wrong / malformed auth -> 401
  const basic = (u, p) => ({ Authorization: "Basic " + Buffer.from(`${u}:${p}`).toString("base64") });
  for (const opts of [
    { token: null },
    { token: "wrong-token-0123456789abcdef" },
    { token: TOKEN.slice(0, -1) },
    { token: null, headers: basic("admin", "wrong-password-0123456789") },
    { token: null, headers: basic("admin", "") },
    { token: null, headers: { Authorization: "Basic !!!" } },
    { token: null, headers: { Authorization: "Bearer " } },
  ]) {
    const res = await api(env, "/v1/admin/crashes", opts);
    assert.equal(res.status, 401);
    assert.match(res.headers.get("WWW-Authenticate"), /^Basic realm=/);
  }

  // Valid Bearer & Basic auth -> 200
  assert.equal((await api(env, "/v1/admin/crashes")).status, 200);
  assert.equal((await api(env, "/v1/admin/crashes", { token: null, headers: basic("agent", TOKEN) })).status, 200);
  assert.equal((await api(env, "/v1/admin/crashes", { token: null, headers: basic("", TOKEN) })).status, 200);
});

test("GET /v1/admin/crashes aggregates non-cleanExit sessions with filters and ordering", async (t) => {
  const env = setup(t);

  await postSession(env, makePayload({ sessionId: "clean-1", outcome: { status: "cleanExit" } }));
  await postSession(
    env,
    makePayload({
      sessionId: "crash-a1",
      versions: { mullionCommit: "aaaa1111bbbb2222" },
      hardware: { chip: "Apple M2 Pro", ramGb: 16, macosVersion: "27.0" },
      app: { nameNormalized: "Cyberpunk 2077", kind: "game" },
      outcome: {
        status: "crash",
        crashSignature: "sig_dx12_pso",
        exceptionCode: "0xc0000005",
        missingModule: null,
      },
    })
  );
  await postSession(
    env,
    makePayload({
      sessionId: "crash-a2",
      versions: { mullionCommit: "aaaa1111bbbb2222" },
      hardware: { chip: "Apple M2 Pro", ramGb: 16, macosVersion: "27.0" },
      app: { nameNormalized: "Cyberpunk 2077", kind: "game" },
      outcome: {
        status: "crash",
        crashSignature: "sig_dx12_pso",
        exceptionCode: "0xc0000005",
        missingModule: null,
      },
    })
  );
  await postSession(
    env,
    makePayload({
      sessionId: "crash-b1",
      versions: { mullionCommit: "cccc3333dddd4444" },
      hardware: { chip: "Apple M4 Max", ramGb: 36, macosVersion: "27.2.1" },
      app: { nameNormalized: "Spider-Man Remastered", kind: "game" },
      outcome: {
        status: "missingDll",
        crashSignature: "sig_missing_xinput",
        exceptionCode: null,
        missingModule: "xinput1_4.dll",
      },
    })
  );

  const allRes = await api(env, "/v1/admin/crashes");
  assert.equal(allRes.status, 200);
  const all = await allRes.json();
  assert.equal(all.crashes.length, 2);
  assert.equal(all.crashes[0].crash_sig, "sig_dx12_pso");
  assert.equal(all.crashes[0].count, 2);
  assert.equal(all.crashes[0].sample_session_id, "crash-a2");
  assert.equal(all.crashes[0].exception_code, "0xc0000005");
  assert.ok(all.crashes[0].last_seen);
  assert.equal(all.crashes[1].crash_sig, "sig_missing_xinput");
  assert.equal(all.crashes[1].count, 1);
  assert.equal(all.crashes[1].missing_module, "xinput1_4.dll");

  // Filters: limit, game, mullion_commit (prefix), chip
  const limited = await (await api(env, "/v1/admin/crashes?limit=1")).json();
  assert.equal(limited.crashes.length, 1);
  assert.equal(limited.crashes[0].crash_sig, "sig_dx12_pso");

  const byGame = await (await api(env, "/v1/admin/crashes?game=spider")).json();
  assert.equal(byGame.crashes.length, 1);
  assert.equal(byGame.crashes[0].game_name, "Spider-Man Remastered");

  const byCommit = await (await api(env, "/v1/admin/crashes?mullion_commit=aaaa1111")).json();
  assert.equal(byCommit.crashes.length, 1);
  assert.equal(byCommit.crashes[0].crash_sig, "sig_dx12_pso");

  const byChip = await (await api(env, "/v1/admin/crashes?chip=M4%20Max")).json();
  assert.equal(byChip.crashes.length, 1);
  assert.equal(byChip.crashes[0].chip, "Apple M4 Max");
});

test("GET /v1/admin/perf aggregates FPS metrics grouped by game, chip, commits, and metal_api", async (t) => {
  const env = setup(t);

  // Ignored because fps_avg is null
  await postSession(
    env,
    makePayload({
      sessionId: "no-fps",
      metrics: { metalApi: "metal4" },
    })
  );

  await postSession(
    env,
    makePayload({
      sessionId: "p1",
      versions: { wineCommit: "w1", fexCommit: "f1", mullionCommit: "m111111" },
      hardware: { chip: "Apple M4 Max", ramGb: 36, macosVersion: "27.2" },
      app: { nameNormalized: "Spider-Man Remastered", kind: "game" },
      metrics: { fpsAvg: 60.0, fpsP1: 40.0, p95Ms: 20.0, stutters50ms: 4, metalApi: "metal4" },
    })
  );
  await postSession(
    env,
    makePayload({
      sessionId: "p2",
      versions: { wineCommit: "w1", fexCommit: "f1", mullionCommit: "m111111" },
      hardware: { chip: "Apple M4 Max", ramGb: 36, macosVersion: "27.2" },
      app: { nameNormalized: "Spider-Man Remastered", kind: "game" },
      metrics: { fpsAvg: 80.0, fpsP1: 50.0, p95Ms: 14.0, stutters50ms: 2, metalApi: "metal4" },
    })
  );
  await postSession(
    env,
    makePayload({
      sessionId: "p3",
      versions: { wineCommit: "w1", fexCommit: "f2", mullionCommit: "m222222" },
      hardware: { chip: "Apple M1", ramGb: 16, macosVersion: "27.0" },
      app: { nameNormalized: "GravityMark", kind: "game" },
      metrics: { fpsAvg: 45.0, fpsP1: 30.0, p95Ms: 26.0, stutters50ms: 1, metalApi: "metal3" },
    })
  );

  const res = await api(env, "/v1/admin/perf");
  assert.equal(res.status, 200);
  const body = await res.json();
  assert.equal(body.perf.length, 2);

  const sm = body.perf[0];
  assert.equal(sm.game_name, "Spider-Man Remastered");
  assert.equal(sm.sessions, 2);
  assert.equal(sm.avg_fps, 70);
  assert.equal(sm.avg_fps_p1, 45);
  assert.equal(sm.avg_p95_ms, 17);
  assert.equal(sm.total_stutters, 6);
  assert.equal(sm.metal_api, "metal4");

  const filtered = await (await api(env, "/v1/admin/perf?game=Gravity&chip=M1&mullion_commit=m222")).json();
  assert.equal(filtered.perf.length, 1);
  assert.equal(filtered.perf[0].game_name, "GravityMark");
  assert.equal(filtered.perf[0].avg_fps, 45);
});

test("GET /v1/admin/sessions/:id returns stored row plus parsed payload", async (t) => {
  const env = setup(t);
  const payload = makePayload({ sessionId: "sess-lookup-42" });
  const ingest = await (await postSession(env, payload)).json();

  const resByRowId = await api(env, `/v1/admin/sessions/${ingest.id}`);
  assert.equal(resByRowId.status, 200);
  const data = await resByRowId.json();
  assert.equal(data.id, ingest.id);
  assert.equal(data.session_id, "sess-lookup-42");
  assert.equal(data.game_name, "Spider-Man Remastered");
  assert.deepEqual(data.payload, payload);

  const resBySessionId = await api(env, "/v1/admin/sessions/sess-lookup-42");
  assert.equal(resBySessionId.status, 200);
  assert.equal((await resBySessionId.json()).id, ingest.id);

  assert.equal((await api(env, "/v1/admin/sessions/99999")).status, 404);
  assert.equal((await api(env, "/v1/unknown")).status, 404);
});

test("POST /v1/session maps exact Swift SessionTelemetryPayload Codable JSON fields", async (t) => {
  const env = setup(t);
  const swiftPayload = {
    schemaVersion: 1,
    sessionID: "SWIFT-UUID-9988",
    createdAt: "2026-12-17T22:00:00Z",
    build: {
      appVersion: "1.0.0",
      buildNumber: "42",
      wineCommit: "ec6a99c1",
      fexCommit: "c2e74d82",
      mullionCommit: "76d76041",
    },
    hardware: {
      chip: "Apple M4 Max",
      ramGB: 36,
      macOSVersion: "27.2.1",
      displayHz: 120,
    },
    app: {
      nameNormalized: "Spider-Man Remastered",
      kind: "game",
      peArch: "x64",
      durationSec: 421.5,
    },
    outcome: {
      status: "cleanExit",
      exitCode: 0,
      redactedLogTail: "",
    },
    perf: {
      fpsAvg: 91.2,
      fpsP1: 64.8,
      frameTimeP95Ms: 13.5,
      stuttersOver50Ms: 1,
      framesTotal: 38400,
      psoCompiles: 88,
      peakRamMB: 9800,
      thermalPeak: "fair",
      lowPowerMode: false,
      pluggedIn: true,
      profile: "quality",
      metalAPI: "metal4",
      metalFX: true,
      frameGen: true,
      width: 2560,
      height: 1440,
    },
  };

  const res = await postSession(env, swiftPayload);
  assert.equal(res.status, 201);
  const { id } = await res.json();
  const row = await (await api(env, `/v1/admin/sessions/${id}`)).json();
  assert.equal(row.session_id, "SWIFT-UUID-9988");
  assert.equal(row.app_version, "1.0.0");
  assert.equal(row.wine_commit, "ec6a99c1");
  assert.equal(row.fex_commit, "c2e74d82");
  assert.equal(row.mullion_commit, "76d76041");
  assert.equal(row.duration_sec, 421.5);
  assert.equal(row.thermal_peak, "fair");
  assert.equal(row.low_power_mode, 0);
  assert.equal(row.plugged_in, 1);
  assert.equal(row.profile, "quality");
  assert.equal(row.metal_api, "metal4");
  assert.equal(row.metalfx, 1);
  assert.equal(row.framegen, 1);
});
