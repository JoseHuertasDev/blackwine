// BlackWine anonymous telemetry worker (Cloudflare Workers + D1).
// Stores hardware buckets, runtime commit SHAs, crash signatures, and frame-time aggregates.
// Stores zero IP addresses, zero User-Agent strings, and zero personal identifiers.

export const MAX_PAYLOAD_BYTES = 131072; // 128 KiB
export const MIN_ADMIN_TOKEN = 24;

const REALM = 'Basic realm="BlackWine Telemetry", charset="UTF-8"';

export default {
  async fetch(request, env) {
    try {
      return await route(request, env);
    } catch (error) {
      console.error(error && error.stack ? error.stack : String(error));
      return json({ error: "server error" }, 500);
    }
  },
};

async function route(request, env) {
  const url = new URL(request.url);
  const path = url.pathname.replace(/\/+$/, "") || "/";
  const method = request.method;

  if (path === "/health") {
    if (method !== "GET" && method !== "HEAD") {
      return json({ error: "method not allowed" }, 405, { Allow: "GET, HEAD" });
    }
    return method === "HEAD" ? new Response(null, { status: 200 }) : json({ ok: true });
  }

  if (path === "/v1/session") {
    if (method !== "POST") {
      return json({ error: "method not allowed" }, 405, { Allow: "POST" });
    }
    return ingestSession(request, env);
  }

  if (path === "/v1/admin" || path.startsWith("/v1/admin/")) {
    return authorized(request, env, () => routeAdmin(path, method, url, env));
  }

  return json({ error: "not found" }, 404);
}

async function routeAdmin(path, method, url, env) {
  if (path === "/v1/admin/crashes") {
    if (method !== "GET") return json({ error: "method not allowed" }, 405, { Allow: "GET" });
    return listCrashes(url, env);
  }

  if (path === "/v1/admin/perf") {
    if (method !== "GET") return json({ error: "method not allowed" }, 405, { Allow: "GET" });
    return listPerf(url, env);
  }

  const sessionMatch = path.match(/^\/v1\/admin\/sessions\/([^/]+)$/);
  if (sessionMatch) {
    if (method !== "GET") return json({ error: "method not allowed" }, 405, { Allow: "GET" });
    return getSession(decodeURIComponent(sessionMatch[1]), env);
  }

  return json({ error: "not found" }, 404);
}

// MARK: Session ingestion

function cleanText(value, maxLen = 256) {
  if (typeof value !== "string") return null;
  const cleaned = value.replace(/[\u0000-\u001F\u007F]/g, " ").trim();
  if (!cleaned) return null;
  return cleaned.slice(0, maxLen);
}

function toInt(value) {
  if (typeof value === "boolean") return value ? 1 : 0;
  if (typeof value === "number" && Number.isFinite(value)) return Math.trunc(value);
  return null;
}

function toReal(value) {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  return null;
}

function toBoolInt(value) {
  if (typeof value === "boolean") return value ? 1 : 0;
  if (value === 0 || value === 1) return value;
  return null;
}

function firstDefined(...candidates) {
  for (const c of candidates) {
    if (c !== undefined && c !== null) return c;
  }
  return null;
}

export function extractSessionRecord(body) {
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return { error: "expected a JSON object" };
  }

  const schemaVersion = body.schemaVersion;
  if (!Number.isInteger(schemaVersion) || schemaVersion < 1) {
    return { error: "schemaVersion must be a positive integer" };
  }

  const hardware = body.hardware && typeof body.hardware === "object" && !Array.isArray(body.hardware) ? body.hardware : {};
  const app = body.app && typeof body.app === "object" && !Array.isArray(body.app) ? body.app : {};
  const outcome = body.outcome && typeof body.outcome === "object" && !Array.isArray(body.outcome) ? body.outcome : {};
  const build = body.build && typeof body.build === "object" && !Array.isArray(body.build) ? body.build : {};
  const versions = body.versions && typeof body.versions === "object" && !Array.isArray(body.versions) ? body.versions : {};
  const runtime = body.runtime && typeof body.runtime === "object" && !Array.isArray(body.runtime) ? body.runtime : {};
  const metrics = body.metrics && typeof body.metrics === "object" && !Array.isArray(body.metrics) ? body.metrics : {};
  const perf = body.perf && typeof body.perf === "object" && !Array.isArray(body.perf) ? body.perf : {};
  const conditions = body.conditions && typeof body.conditions === "object" && !Array.isArray(body.conditions) ? body.conditions : {};
  const settings = body.settings && typeof body.settings === "object" && !Array.isArray(body.settings) ? body.settings : {};
  const crash = body.crash && typeof body.crash === "object" && !Array.isArray(body.crash) ? body.crash : {};
  const resolution = firstDefined(metrics.resolution, perf.resolution, body.resolution) || {};

  const chip = cleanText(hardware.chip, 128);
  if (!chip) return { error: "hardware.chip is required" };

  const gameName = cleanText(firstDefined(app.nameNormalized, app.name_normalized), 256);
  if (!gameName) return { error: "app.nameNormalized is required" };

  const outcomeStatus = cleanText(outcome.status, 64);
  if (!outcomeStatus) return { error: "outcome.status is required" };

  const createdAt = new Date().toISOString();
  const sessionId = cleanText(firstDefined(body.sessionID, body.sessionId, body.session_id), 128) || crypto.randomUUID();
  const appVersion = cleanText(firstDefined(build.appVersion, body.appVersion, body.blackwineVersion, body.app_version), 64) || "unknown";
  const ramGb = toInt(firstDefined(hardware.ramGb, hardware.ramGB, hardware.ram_gb)) ?? 0;
  const macosVersion = cleanText(firstDefined(hardware.macosVersion, hardware.macOSVersion, hardware.macos_version), 64) || "unknown";
  const appKind = cleanText(firstDefined(app.kind, app.appKind, app.app_kind), 64) || "unknown";

  const record = {
    created_at: createdAt,
    schema_version: schemaVersion,
    session_id: sessionId,
    app_version: appVersion,
    wine_commit: cleanText(firstDefined(build.wineCommit, versions.wineCommit, runtime.wineCommit, body.wineCommit, build.wine_commit, versions.wine_commit, runtime.wine_commit, body.wine_commit), 64),
    fex_commit: cleanText(firstDefined(build.fexCommit, versions.fexCommit, runtime.fexCommit, body.fexCommit, build.fex_commit, versions.fex_commit, runtime.fex_commit, body.fex_commit), 64),
    mullion_commit: cleanText(firstDefined(build.mullionCommit, versions.mullionCommit, runtime.mullionCommit, body.mullionCommit, build.mullion_commit, versions.mullion_commit, runtime.mullion_commit, body.mullion_commit), 64),
    chip,
    ram_gb: ramGb,
    macos_version: macosVersion,
    display_hz: toInt(firstDefined(hardware.displayHz, hardware.display_hz)),
    game_name: gameName,
    app_kind: appKind,
    pe_arch: cleanText(firstDefined(app.peArch, app.arch, app.pe_arch), 32),
    duration_sec: toReal(firstDefined(app.durationSec, app.durationSeconds, app.duration_sec, outcome.durationSec, outcome.durationSeconds, outcome.duration_sec, body.durationSec, body.duration_sec)),
    outcome: outcomeStatus,
    crash_sig: cleanText(firstDefined(outcome.crashSignature, outcome.crashSignatureHash, outcome.crashSig, outcome.crash_sig, crash.signature, crash.sig), 256),
    exception_code: cleanText(firstDefined(outcome.exceptionCode, outcome.exception_code, crash.exceptionCode, crash.exception_code), 64),
    missing_module: cleanText(firstDefined(outcome.missingModule, outcome.missing_module, crash.missingModule, crash.missing_module), 128),
    fps_avg: toReal(firstDefined(metrics.fpsAvg, perf.fpsAvg, metrics.fps_avg, perf.fps_avg)),
    fps_p1: toReal(firstDefined(metrics.fpsP1, perf.fpsP1, metrics.fps_p1, perf.fps_p1)),
    p95_ms: toReal(firstDefined(metrics.p95Ms, metrics.frameTimeP95Ms, perf.p95Ms, perf.frameTimeP95Ms, metrics.p95_ms, metrics.frame_time_p95_ms)),
    stutters_50ms: toInt(firstDefined(metrics.stutters50ms, metrics.stuttersOver50ms, perf.stutters50ms, perf.stuttersOver50ms, metrics.stutters_50ms, metrics.stutters_over_50ms)),
    frames_total: toInt(firstDefined(metrics.framesTotal, perf.framesTotal, metrics.frames_total, perf.frames_total)),
    pso_compiles: toInt(firstDefined(metrics.psoCompiles, perf.psoCompiles, metrics.pso_compiles, perf.pso_compiles)),
    peak_ram_mb: toInt(firstDefined(metrics.peakRamMb, metrics.peakRamMB, perf.peakRamMb, perf.peakRamMB, metrics.peak_ram_mb)),
    thermal_peak: cleanText(firstDefined(conditions.thermalPeak, perf.thermalPeak, metrics.thermalPeak, hardware.thermalPeak, conditions.thermal_peak, body.thermalPeak), 32),
    low_power_mode: toBoolInt(firstDefined(conditions.lowPowerMode, perf.lowPowerMode, hardware.lowPowerMode, conditions.low_power_mode, body.lowPowerMode)),
    plugged_in: toBoolInt(firstDefined(conditions.pluggedIn, perf.pluggedIn, hardware.pluggedIn, conditions.plugged_in, body.pluggedIn)),
    profile: cleanText(firstDefined(settings.profile, perf.profile, body.profile), 64),
    metal_api: cleanText(firstDefined(metrics.metalApi, metrics.metalAPI, perf.metalApi, perf.metalAPI, settings.metalApi, settings.metalAPI, metrics.metal_api, body.metalApi), 32),
    metalfx: toBoolInt(firstDefined(metrics.metalfx, metrics.metalFX, perf.metalfx, perf.metalFX, settings.metalfx, settings.metalFX, body.metalfx)),
    framegen: toBoolInt(firstDefined(metrics.framegen, metrics.frameGen, perf.framegen, perf.frameGen, settings.framegen, settings.frameGen, body.framegen)),
    width: toInt(firstDefined(metrics.width, perf.width, resolution.width)),
    height: toInt(firstDefined(metrics.height, perf.height, resolution.height)),
    payload_json: JSON.stringify(body),
  };

  return { record };
}

async function ingestSession(request, env) {
  const clHeader = request.headers.get("Content-Length");
  if (clHeader !== null) {
    const contentLength = Number(clHeader);
    if (Number.isFinite(contentLength) && contentLength > MAX_PAYLOAD_BYTES) {
      return json({ error: "payload too large" }, 413);
    }
  }

  const rawBuffer = await request.arrayBuffer();
  if (rawBuffer.byteLength > MAX_PAYLOAD_BYTES) {
    return json({ error: "payload too large" }, 413);
  }

  const rawText = new TextDecoder("utf-8", { fatal: false }).decode(rawBuffer);
  let body;
  try {
    body = JSON.parse(rawText);
  } catch {
    return json({ error: "invalid JSON" }, 400);
  }

  const { record, error } = extractSessionRecord(body);
  if (error) {
    return json({ error }, 400);
  }

  const sql = `
    INSERT INTO sessions (
      created_at, schema_version, session_id, app_version,
      wine_commit, fex_commit, mullion_commit,
      chip, ram_gb, macos_version, display_hz,
      game_name, app_kind, pe_arch,
      duration_sec, outcome, crash_sig, exception_code, missing_module,
      fps_avg, fps_p1, p95_ms, stutters_50ms, frames_total, pso_compiles, peak_ram_mb,
      thermal_peak, low_power_mode, plugged_in, profile, metal_api, metalfx, framegen,
      width, height, payload_json
    ) VALUES (
      ?1, ?2, ?3, ?4,
      ?5, ?6, ?7,
      ?8, ?9, ?10, ?11,
      ?12, ?13, ?14,
      ?15, ?16, ?17, ?18, ?19,
      ?20, ?21, ?22, ?23, ?24, ?25, ?26,
      ?27, ?28, ?29, ?30, ?31, ?32, ?33,
      ?34, ?35, ?36
    )
  `;

  const result = await env.DB.prepare(sql)
    .bind(
      record.created_at, record.schema_version, record.session_id, record.app_version,
      record.wine_commit, record.fex_commit, record.mullion_commit,
      record.chip, record.ram_gb, record.macos_version, record.display_hz,
      record.game_name, record.app_kind, record.pe_arch,
      record.duration_sec, record.outcome, record.crash_sig, record.exception_code, record.missing_module,
      record.fps_avg, record.fps_p1, record.p95_ms, record.stutters_50ms, record.frames_total, record.pso_compiles, record.peak_ram_mb,
      record.thermal_peak, record.low_power_mode, record.plugged_in, record.profile, record.metal_api, record.metalfx, record.framegen,
      record.width, record.height, record.payload_json
    )
    .run();

  let id = result && result.meta ? result.meta.last_row_id : null;
  if (!id) {
    const last = await env.DB.prepare("SELECT last_insert_rowid() AS id").first();
    id = last ? last.id : null;
  }

  return json({ id }, 201);
}

// MARK: Admin auth

async function authorized(request, env, next) {
  const expected = typeof env.ADMIN_TOKEN === "string" ? env.ADMIN_TOKEN : "";
  if (expected.length < MIN_ADMIN_TOKEN) {
    return json({ error: `ADMIN_TOKEN is not configured (minimum ${MIN_ADMIN_TOKEN} characters)` }, 503);
  }
  const given = suppliedToken(request.headers.get("Authorization") || "");
  if (!given || !(await constantTimeEquals(given, expected))) {
    return json(
      { error: "unauthorized" },
      401,
      { "WWW-Authenticate": REALM, "X-Robots-Tag": "noindex, nofollow" }
    );
  }
  return next();
}

export function suppliedToken(header) {
  if (typeof header !== "string") return "";
  if (header.startsWith("Bearer ")) {
    return header.slice(7).trim();
  }
  if (header.startsWith("Basic ")) {
    try {
      const decoded = new TextDecoder().decode(
        Uint8Array.from(atob(header.slice(6).trim()), (c) => c.charCodeAt(0))
      );
      const colon = decoded.indexOf(":");
      return colon < 0 ? "" : decoded.slice(colon + 1);
    } catch {
      return "";
    }
  }
  return "";
}

async function constantTimeEquals(a, b) {
  const encoder = new TextEncoder();
  const [hashA, hashB] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(a)),
    crypto.subtle.digest("SHA-256", encoder.encode(b)),
  ]);
  const bytesA = new Uint8Array(hashA);
  const bytesB = new Uint8Array(hashB);
  let diff = 0;
  for (let i = 0; i < bytesA.length; i++) {
    diff |= bytesA[i] ^ bytesB[i];
  }
  return diff === 0;
}

// MARK: Admin queries

function parseLimit(url, defaultLimit = 50, maxLimit = 500) {
  const raw = url.searchParams.get("limit");
  if (raw === null || raw === "") return defaultLimit;
  const parsed = Number(raw);
  if (!Number.isFinite(parsed) || parsed < 1) return defaultLimit;
  return Math.min(Math.trunc(parsed), maxLimit);
}

function buildFilterClauses(url, baseClauses = []) {
  const where = [...baseClauses];
  const values = [];

  const game = (url.searchParams.get("game") || "").trim();
  if (game) {
    values.push(game);
    where.push(`instr(lower(game_name), lower(?${values.length})) > 0`);
  }

  const mullionCommit = (url.searchParams.get("mullion_commit") || "").trim();
  if (mullionCommit) {
    values.push(mullionCommit);
    where.push(`lower(substr(COALESCE(mullion_commit, ''), 1, length(?${values.length}))) = lower(?${values.length})`);
  }

  const chip = (url.searchParams.get("chip") || "").trim();
  if (chip) {
    values.push(chip);
    where.push(`instr(lower(chip), lower(?${values.length})) > 0`);
  }

  return { where, values };
}

async function listCrashes(url, env) {
  const { where, values } = buildFilterClauses(url, ["outcome != 'cleanExit'"]);
  const limit = parseLimit(url, 50, 500);
  values.push(limit);

  const sql = `
    WITH filtered AS (
      SELECT
        id, created_at, session_id, crash_sig, outcome, game_name,
        mullion_commit, chip, exception_code, missing_module
      FROM sessions
      WHERE ${where.join(" AND ")}
    ),
    grouped AS (
      SELECT
        crash_sig, outcome, game_name, mullion_commit, chip,
        COUNT(*) AS count,
        MAX(created_at) AS last_seen,
        MAX(id) AS latest_id
      FROM filtered
      GROUP BY crash_sig, outcome, game_name, mullion_commit, chip
    )
    SELECT
      g.crash_sig,
      g.outcome,
      g.game_name,
      g.mullion_commit,
      g.chip,
      g.count,
      g.last_seen,
      s.session_id AS sample_session_id,
      s.exception_code,
      s.missing_module
    FROM grouped g
    JOIN sessions s ON s.id = g.latest_id
    ORDER BY g.count DESC, g.last_seen DESC, g.latest_id DESC
    LIMIT ?${values.length}
  `;

  const { results } = await env.DB.prepare(sql).bind(...values).all();
  return json({ crashes: results });
}

async function listPerf(url, env) {
  const { where, values } = buildFilterClauses(url, ["fps_avg IS NOT NULL"]);
  const limit = parseLimit(url, 50, 500);
  values.push(limit);

  const sql = `
    SELECT
      game_name,
      chip,
      mullion_commit,
      fex_commit,
      metal_api,
      COUNT(*) AS sessions,
      AVG(fps_avg) AS avg_fps,
      AVG(fps_p1) AS avg_fps_p1,
      AVG(p95_ms) AS avg_p95_ms,
      COALESCE(SUM(stutters_50ms), 0) AS total_stutters
    FROM sessions
    WHERE ${where.join(" AND ")}
    GROUP BY game_name, chip, mullion_commit, fex_commit, metal_api
    ORDER BY sessions DESC, avg_fps DESC
    LIMIT ?${values.length}
  `;

  const { results } = await env.DB.prepare(sql).bind(...values).all();
  return json({ perf: results });
}

async function getSession(rawId, env) {
  let row = null;
  if (/^\d{1,15}$/.test(rawId)) {
    row = await env.DB.prepare("SELECT * FROM sessions WHERE id = ?1").bind(Number(rawId)).first();
  } else if (/^[A-Za-z0-9._-]{1,128}$/.test(rawId)) {
    row = await env.DB.prepare("SELECT * FROM sessions WHERE session_id = ?1").bind(rawId).first();
  } else {
    return json({ error: "invalid session id" }, 400);
  }

  if (!row) {
    return json({ error: "session not found" }, 404);
  }

  let payload = null;
  try {
    payload = JSON.parse(row.payload_json);
  } catch {
    payload = null;
  }

  return json({ ...row, payload });
}

// MARK: Helpers

function json(value, status = 200, headers = {}) {
  return new Response(JSON.stringify(value), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
      ...headers,
    },
  });
}
