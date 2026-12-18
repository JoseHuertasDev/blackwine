CREATE TABLE IF NOT EXISTS sessions (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  created_at TEXT NOT NULL,
  schema_version INTEGER NOT NULL,
  session_id TEXT NOT NULL,
  app_version TEXT NOT NULL,
  wine_commit TEXT,
  fex_commit TEXT,
  mullion_commit TEXT,
  chip TEXT NOT NULL,
  ram_gb INTEGER NOT NULL,
  macos_version TEXT NOT NULL,
  display_hz INTEGER,
  game_name TEXT NOT NULL,
  app_kind TEXT NOT NULL,
  pe_arch TEXT,
  duration_sec REAL,
  outcome TEXT NOT NULL,
  crash_sig TEXT,
  exception_code TEXT,
  missing_module TEXT,
  fps_avg REAL,
  fps_p1 REAL,
  p95_ms REAL,
  stutters_50ms INTEGER,
  frames_total INTEGER,
  pso_compiles INTEGER,
  peak_ram_mb INTEGER,
  thermal_peak TEXT,
  low_power_mode INTEGER,
  plugged_in INTEGER,
  profile TEXT,
  metal_api TEXT,
  metalfx INTEGER,
  framegen INTEGER,
  width INTEGER,
  height INTEGER,
  payload_json TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_sessions_crash_sig_created_at ON sessions (crash_sig, created_at);
CREATE INDEX IF NOT EXISTS idx_sessions_game_name_created_at ON sessions (game_name, created_at);
CREATE INDEX IF NOT EXISTS idx_sessions_mullion_commit_created_at ON sessions (mullion_commit, created_at);
CREATE INDEX IF NOT EXISTS idx_sessions_created_at ON sessions (created_at);
