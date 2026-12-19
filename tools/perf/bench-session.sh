#!/bin/zsh
# BlackWine Performance Lab ("Túnel de Viento") session runner.
#
# Launches a Windows game under BlackWine's native ARM64 runtime (0% Rosetta)
# with clean, reproducible instrumentation modes and writes all artifacts into
# `perf-runs/<app-slug>/<timestamp>-<mode>-<label>/`:
#   - meta.json         (hardware, thermal/power state, git SHAs, mode/flags)
#   - metrics.json      (BLACKWINE_METRICS_OUT)
#   - game.log          (stdout+stderr with elapsed timestamps)
#   - fex_stats.json    (FEX_PROFILESTATS=1 via tools/perf/fex-stats.py)
#   - mullion-*.diag    (optional, with --mullion-profile)
#   - trace.trace       (optional, with --xctrace "<Template>")
#   - gputrace/         (with --mode gputrace)
#   - summary.json & report.md (generated automatically on exit)
#
# Usage examples:
#   zsh tools/perf/bench-session.sh --app "Spider Man" --mode clean --no-framegen --label baseline-high-100
#   zsh tools/perf/bench-session.sh --app "Spider Man" --mode diag --no-framegen --xctrace "Metal System Trace"
#   zsh tools/perf/bench-session.sh --app "Spider Man" --mode gputrace --label manhattan-high

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h:h}"
OUT_ROOT="${BW_PERF_ROOT:-$REPO_ROOT/perf-runs}"

APP_QUERY=""
EXE_PATH=""
PREFIX_PATH=""
MODE="clean"
LABEL=""
NO_FRAMEGEN=0
FORCE_FRAMEGEN=0
METAL_API="auto"
ENABLE_HUD=0
MULLION_PROFILE=0
ENABLE_FEX_STATS=0
XCTRACE_TEMPLATE=""
XCTRACE_DELAY=20
XCTRACE_DURATION=20
CAPTURE_AT=0
DURATION=0
DRY_RUN=0
EXTRA_ARGS=()

usage() {
  cat <<'EOF'
Usage: zsh tools/perf/bench-session.sh [options] [-- <extra-game-args...>]

Target (choose one):
  --app <name-or-uuid>      Resolve game & prefix from BlackWine library.json
  --exe <path/to/game.exe>  Launch a specific Windows .exe directly
  --prefix <path>           Wine prefix path (optional with --app)

Mode:
  --mode clean              Official FPS run: ONLY BLACKWINE_METRICS_OUT (zero profiler overhead)
  --mode diag               Diagnostics: MULLION_GPU_STATS=1 + FEX_PROFILESTATS=1 + SHADER/SYNC traces
  --mode gputrace           Metal GPU Frame Capture (forces BLACKWINE_DISABLE_FRAMEGEN=1)

Options:
  --label <slug>            Short label for the session folder (e.g. baseline-high-100)
  --no-framegen             Disable Alloy Frame Generation (BLACKWINE_DISABLE_FRAMEGEN=1)
  --framegen                Force Alloy Frame Generation on (ignored in gputrace mode)
  --metal3 | --metal4       Override Metal API (default: auto by Apple Silicon generation)
  --hud                     Enable Metal Performance HUD (MTL_HUD_ENABLED=1)
  --mullion-profile         Enable MULLION_DIAG=profile (winemetal thunk + cmdbuf timing)
  --fex-stats               Enable FEX_PROFILESTATS=1 (note: macOS FEX SHM requires >=1MB upfront for >31 threads)
  --xctrace <template>      Attach xcrun xctrace to game PID (e.g. "Metal System Trace", "Time Profiler", "Game Performance")
  --xctrace-delay <sec>     Seconds after game PID appears before starting xctrace (default: 20)
  --xctrace-duration <sec>  xctrace recording duration in seconds (default: 20)
  --capture-at <sec>        In gputrace mode, auto-trigger capture N seconds after game PID appears
  --duration <sec>          Auto-stop session cleanly after N seconds (0 = wait until you quit the game)
  --dry-run                 Print resolved launch command & environment without running
  -h, --help                Show this help
EOF
}

while (( $# > 0 )); do
  case "$1" in
    --app) APP_QUERY="$2"; shift 2 ;;
    --exe) EXE_PATH="$2"; shift 2 ;;
    --prefix) PREFIX_PATH="$2"; shift 2 ;;
    --mode) MODE="$2"; shift 2 ;;
    --label) LABEL="$2"; shift 2 ;;
    --no-framegen) NO_FRAMEGEN=1; shift ;;
    --framegen) FORCE_FRAMEGEN=1; shift ;;
    --metal3) METAL_API="metal3"; shift ;;
    --metal4) METAL_API="metal4"; shift ;;
    --hud) ENABLE_HUD=1; shift ;;
    --mullion-profile) MULLION_PROFILE=1; shift ;;
    --fex-stats) ENABLE_FEX_STATS=1; shift ;;
    --xctrace) XCTRACE_TEMPLATE="$2"; shift 2 ;;
    --xctrace-delay) XCTRACE_DELAY="$2"; shift 2 ;;
    --xctrace-duration) XCTRACE_DURATION="$2"; shift 2 ;;
    --capture-at) CAPTURE_AT="$2"; shift 2 ;;
    --duration) DURATION="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; EXTRA_ARGS=("$@"); break ;;
    *) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

case "$MODE" in
  clean|diag|gputrace) ;;
  *) echo "error: --mode must be clean, diag, or gputrace (got '$MODE')" >&2; exit 2 ;;
esac

if [[ -z "$APP_QUERY" && -z "$EXE_PATH" ]]; then
  echo "error: provide --app <name-or-uuid> or --exe <path>" >&2
  exit 2
fi

# Resolve app + prefix from BlackWine's library.json when --app is used
APP_NAME=""
APP_FRAMEGEN_DEFAULT=0
APP_METAL4_DEFAULT=1
APP_METALFX_SPATIAL=0

if [[ -n "$APP_QUERY" ]]; then
  eval "$(python3 - "$APP_QUERY" <<'PY'
import json, shlex, sys, urllib.parse
from pathlib import Path

query = sys.argv[1].strip().lower()
support = Path.home() / "Library/Application Support/BlackWine"
lib_path = support / "library.json"
pfx_path = support / "prefixes.json"
if not lib_path.exists():
    print('echo "error: library.json not found" >&2; exit 1')
    sys.exit(0)

lib = json.loads(lib_path.read_text(encoding="utf-8"))
apps = lib.get("apps", [])
match = None
for a in apps:
    if a.get("id", "").lower() == query or a.get("name", "").lower() == query:
        match = a
        break
if match is None:
    for a in apps:
        if query in a.get("name", "").lower() or query in a.get("executableRelativePath", "").lower():
            match = a
            break
if match is None:
    names = ", ".join(a.get("name", "?") for a in apps)
    print(f'echo {shlex.quote(f"error: app not found for {query!r}. Available: {names}")} >&2; exit 1')
    sys.exit(0)

def file_url_to_path(url_str: str) -> str:
    if url_str.startswith("file://"):
        return urllib.parse.unquote(urllib.parse.urlparse(url_str).path)
    return url_str

folder = Path(file_url_to_path(match["folder"]))
exe = folder / match["executableRelativePath"]
pfx_id = match.get("prefixID")
pfx_dir = ""
if pfx_path.exists() and pfx_id:
    pdata = json.loads(pfx_path.read_text(encoding="utf-8"))
    plist = pdata if isinstance(pdata, list) else pdata.get("prefixes", [])
    for p in plist:
        if isinstance(p, dict) and p.get("id") == pfx_id:
            pfx_dir = file_url_to_path(p["path"])
            break
if not pfx_dir and pfx_id:
    pfx_dir = str(support / "Prefixes" / pfx_id)

g = match.get("graphics", {})
print(f"APP_NAME={shlex.quote(match['name'])}")
print(f"EXE_PATH={shlex.quote(str(exe))}")
print(f"PREFIX_PATH_RESOLVED={shlex.quote(pfx_dir)}")
print(f"APP_FRAMEGEN_DEFAULT={1 if g.get('frameGeneration', False) else 0}")
print(f"APP_METAL4_DEFAULT={1 if g.get('preferMetal4', True) else 0}")
print(f"APP_METALFX_SPATIAL={1 if g.get('metalFXUpscaling', False) else 0}")
PY
)"
  [[ -z "$PREFIX_PATH" ]] && PREFIX_PATH="$PREFIX_PATH_RESOLVED"
else
  APP_NAME="${${EXE_PATH:t}:r}"
  if [[ -z "$PREFIX_PATH" ]]; then
    PREFIX_PATH="$HOME/Library/Application Support/BlackWine/Prefixes/portable"
  fi
fi

if [[ ! -f "$EXE_PATH" ]]; then
  echo "error: executable not found: $EXE_PATH" >&2
  exit 1
fi
if [[ ! -d "$PREFIX_PATH" ]]; then
  echo "error: prefix directory not found: $PREFIX_PATH" >&2
  exit 1
fi

# Discover native ARM64 BlackWine runtime (prefer BLACKWINE_RUNTIME -> ~/.blackwine/runtime -> /Applications/BlackWine.app)
RUNTIME_ROOT=""
for cand in \
  "${BLACKWINE_RUNTIME:-}" \
  "$HOME/.blackwine/runtime" \
  "/Applications/BlackWine.app/Contents/Resources/runtime" \
  "$HOME/Library/Application Support/BlackWine/runtime"
do
  [[ -z "$cand" ]] && continue
  if [[ -x "$cand/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine" ]]; then
    RUNTIME_ROOT="$cand"
    WINE_BIN="$cand/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine"
    break
  elif [[ -x "$cand/bin/wine" ]]; then
    RUNTIME_ROOT="$cand"
    WINE_BIN="$cand/bin/wine"
    break
  fi
done

if [[ -z "$RUNTIME_ROOT" ]]; then
  echo "error: BlackWine ARM64 runtime not found." >&2
  exit 1
fi

# Detect Apple Silicon generation (M1/M2/M3 use pre-M4 tuning matching WineBackend.swift)
CHIP_BRAND="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo 'Apple Silicon')"
RAM_BYTES="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
RAM_GB="$(( RAM_BYTES / 1073741824 ))"
MACOS_VER="$(sw_vers -productVersion 2>/dev/null || echo unknown)"
PRE_M4=0
if [[ "$CHIP_BRAND" =~ "Apple M[123]" ]]; then
  PRE_M4=1
fi

# Session directory
APP_SLUG="$(print -r -- "$APP_NAME" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-|-$//g')"
STAMP="$(date +%Y%m%d-%H%M%S)"
SUFFIX="$MODE"
[[ -n "$LABEL" ]] && SUFFIX="${SUFFIX}-$(print -r -- "$LABEL" | sed -E 's/[^A-Za-z0-9._-]+/-/g')"
SESSION_DIR="$OUT_ROOT/$APP_SLUG/${STAMP}-${SUFFIX}"
(( DRY_RUN == 0 )) && mkdir -p "$SESSION_DIR"

EXE_DIR="${EXE_PATH:h}"
EXE_FILENAME="${EXE_PATH:t}"
EXE_BASENAME="${EXE_FILENAME%.exe}"
EXE_BASENAME="${EXE_BASENAME%.EXE}"

FEX_CACHE_DIR="$HOME/Library/Caches/blackwine/fex"
FEX_CACHE_WIN="Z:${FEX_CACHE_DIR//\//\\}\\"

# Build clean environment matching WineBackend.swift
typeset -a ENV_ARGS
ENV_ARGS=(
  "WINEPREFIX=$PREFIX_PATH"
  "WINE_4K_PAGES=1"
  "WINEMSYNC=1"
  "WINE_NO_WAIT_WINDOW=1"
  "FEX_TSOENABLED=1"
  "FEX_ENABLECODECACHINGWIP=1"
  "FEX_APP_CACHE_LOCATION=$FEX_CACHE_WIN"
  "FEX_APP_DATA_LOCATION=$FEX_CACHE_DIR"
  "WINEDLLOVERRIDES=mshtml=;amd_fidelityfx_dx12=b"
  "BLACKWINE_METRICS_OUT=$SESSION_DIR/metrics.json"
  "BLACKWINE_APP_NAME=$APP_NAME"
  "BLACKWINE_APP_CATEGORY=public.app-category.games"
)

# Metal 3 vs Metal 4 selection
USE_METAL4=0
if [[ "$METAL_API" == "metal4" ]]; then
  USE_METAL4=1
elif [[ "$METAL_API" == "metal3" ]]; then
  USE_METAL4=0
elif (( PRE_M4 == 0 && APP_METAL4_DEFAULT == 1 )); then
  USE_METAL4=1
fi
ENV_ARGS+=("DXMT_ENABLE_METAL4=$USE_METAL4" "MULLION_D3D12_METAL4=$USE_METAL4")

if (( PRE_M4 == 1 )); then
  ENV_ARGS+=(
    "MULLION_D3D12_RAYTRACING=0"
    "MULLION_AIRCONV_SKIP=anisotropic-gradients,cbuffer-bounds,hoist-loads"
  )
fi
if [[ -n "${BENCH_DXMT_TEMP_O2:-}" ]]; then
  ENV_ARGS+=("DXMT_TEMP_O2=$BENCH_DXMT_TEMP_O2")
fi

if (( APP_METALFX_SPATIAL == 1 )); then
  ENV_ARGS+=("MULLION_METALFX_SPATIAL_SWAPCHAIN=1")
fi

# Frame Generation policy
USE_FRAMEGEN=$APP_FRAMEGEN_DEFAULT
(( FORCE_FRAMEGEN == 1 )) && USE_FRAMEGEN=1
(( NO_FRAMEGEN == 1 )) && USE_FRAMEGEN=0
if [[ "$MODE" == "gputrace" ]]; then
  # Mandatory per CLAUDE.md: Alloy FrameGen crashes under Metal Capture
  USE_FRAMEGEN=0
fi

FG_DYLIB="$RUNTIME_ROOT/lib/frame-gen/libAlloyFrameGen.dylib"
if (( USE_FRAMEGEN == 1 )) && [[ -f "$FG_DYLIB" ]]; then
  ENV_ARGS+=("DYLD_INSERT_LIBRARIES=$FG_DYLIB" "ALLOY_FRAMEGEN=1")
else
  ENV_ARGS+=("BLACKWINE_DISABLE_FRAMEGEN=1" "ALLOY_FRAMEGEN=0")
fi

if (( ENABLE_HUD == 1 )); then
  ENV_ARGS+=("MTL_HUD_ENABLED=1" "MTL_HUD_EXTRA_ELEMENTS=layerscale")
fi

# Mode-specific instrumentation
case "$MODE" in
  clean)
    ENV_ARGS+=(
      "WINEDEBUG=-all"
      "MULLION_LOG_LEVEL=warn"
    )
    ;;
  diag)
    ENV_ARGS+=(
      "WINEDEBUG=fixme-all,err-sync"
      "MULLION_LOG_LEVEL=warn"
      "MULLION_GPU_STATS=1"
      "MULLION_TRACE_SHADER=1"
      "MULLION_TRACE_SYNC=1"
    )
    if (( ENABLE_FEX_STATS == 1 )); then
      ENV_ARGS+=("FEX_PROFILESTATS=1")
    fi
    if (( MULLION_PROFILE == 1 )); then
      ENV_ARGS+=(
        "MULLION_DIAG=profile"
        "MULLION_DIAG_PATH=$SESSION_DIR"
      )
    fi
    ;;
  gputrace)
    (( DRY_RUN == 0 )) && mkdir -p "$SESSION_DIR/gputrace"
    ENV_ARGS+=(
      "WINEDEBUG=fixme-all,err-sync"
      "MULLION_LOG_LEVEL=warn"
      "MULLION_GPU_STATS=1"
      "MTL_CAPTURE_ENABLED=1"
      "MULLION_CAPTURE_EXECUTABLE=$EXE_BASENAME"
      "MULLION_CAPTURE_PATH=$SESSION_DIR/gputrace"
      "MULLION_CAPTURE_TRIGGER=$SESSION_DIR/cap_trigger"
    )
    ;;
esac

if (( DRY_RUN == 1 )); then
  print -r -- "================================================================"
  print -r -- " BlackWine Performance Lab (DRY RUN)"
  print -r -- "================================================================"
  print -r -- " Session : $SESSION_DIR"
  print -r -- " App     : $APP_NAME ($EXE_FILENAME)"
  print -r -- " Runtime : $RUNTIME_ROOT"
  print -r -- " Mode    : $MODE (Metal=$( (( USE_METAL4 == 1 )) && print -r -- 4 || print -r -- 3 ), FrameGen=$( (( USE_FRAMEGEN == 1 )) && print -r -- ON || print -r -- OFF ))"
  [[ -n "$XCTRACE_TEMPLATE" ]] && print -r -- " xctrace : $XCTRACE_TEMPLATE (delay=${XCTRACE_DELAY}s, dur=${XCTRACE_DURATION}s)"
  print -r -- "================================================================"
  print -r -- "Command:"
  typeset -a Q_ENV=()
  local kv
  for kv in "${ENV_ARGS[@]}"; do
    Q_ENV+=("${(q)kv}")
  done
  print -r -- "  cd ${(q)EXE_DIR} && env ${Q_ENV[*]} ${(q)WINE_BIN} start /wait /unix ${(q)EXE_PATH} ${EXTRA_ARGS[*]}"
  exit 0
fi

# Write meta.json
python3 - "$SESSION_DIR/meta.json" "$REPO_ROOT" "$APP_NAME" "$EXE_PATH" "$PREFIX_PATH" "$RUNTIME_ROOT" "$MODE" "$LABEL" "$CHIP_BRAND" "$RAM_GB" "$MACOS_VER" "$USE_METAL4" "$USE_FRAMEGEN" "$XCTRACE_TEMPLATE" "${ENV_ARGS[@]}" <<'PY'
import json, subprocess, sys, time
from pathlib import Path

(
    out_path, repo_root, app_name, exe_path, prefix_path, runtime_root,
    mode, label, chip, ram_gb, macos, use_metal4, use_fg, xctrace_tpl, *env_list
) = sys.argv[1:]

def git_sha(path: Path) -> str:
    try:
        return subprocess.check_output(
            ["git", "-C", str(path), "rev-parse", "--short", "HEAD"],
            stderr=subprocess.DEVNULL, text=True
        ).strip()
    except Exception:
        return "unknown"

home = Path.home()
shas = {
    "blackwine": git_sha(Path(repo_root)),
    "mullion": git_sha(home / ".blackwine/src/mullion"),
    "wine": git_sha(home / ".blackwine/src/wine"),
    "fex": git_sha(home / ".blackwine/src/fex"),
}

power_source = "unknown"
try:
    pm = subprocess.check_output(["pmset", "-g", "batt"], text=True, stderr=subprocess.DEVNULL)
    if "AC Power" in pm:
        power_source = "AC"
    elif "Battery Power" in pm:
        power_source = "Battery"
except Exception:
    pass

env_dict = {}
for item in env_list:
    if "=" in item:
        k, v = item.split("=", 1)
        env_dict[k] = v

meta = {
    "started_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    "app_name": app_name,
    "executable": exe_path,
    "prefix": prefix_path,
    "runtime": runtime_root,
    "mode": mode,
    "label": label,
    "chip": chip,
    "ram_gb": int(ram_gb),
    "macos": macos,
    "power_source": power_source,
    "metal_api": "metal4" if use_metal4 == "1" else "metal3",
    "framegen": use_fg == "1",
    "xctrace_template": xctrace_tpl or None,
    "git_shas": shas,
    "env": env_dict,
}
Path(out_path).write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")
PY

echo "================================================================"
echo " BlackWine Performance Lab"
echo "================================================================"
echo " Session : $SESSION_DIR"
echo " App     : $APP_NAME ($EXE_FILENAME)"
echo " Runtime : $RUNTIME_ROOT"
echo " Mode    : $MODE (Metal=$( (( USE_METAL4 == 1 )) && echo 4 || echo 3 ), FrameGen=$( (( USE_FRAMEGEN == 1 )) && echo ON || echo OFF ))"
if [[ "$MODE" == "gputrace" ]]; then
  echo " Trigger : touch \"$SESSION_DIR/cap_trigger\""
  (( CAPTURE_AT > 0 )) && echo " AutoCap : ${CAPTURE_AT}s after game starts"
fi
[[ -n "$XCTRACE_TEMPLATE" ]] && echo " xctrace : $XCTRACE_TEMPLATE (delay=${XCTRACE_DELAY}s, dur=${XCTRACE_DURATION}s)"
echo "================================================================"

if (( DRY_RUN == 1 )); then
  echo "[dry-run] Command:"
  echo "  cd ${(q)EXE_DIR} && env ${ENV_ARGS[*]} ${(q)WINE_BIN} start /wait /unix ${(q)EXE_PATH} ${EXTRA_ARGS[*]}"
  exit 0
fi

# Background helpers cleanup
FEX_PID=""
WATCHER_PID=""
GAME_LAUNCH_PID=""

cleanup() {
  if [[ -n "$WATCHER_PID" ]] && kill -0 "$WATCHER_PID" 2>/dev/null; then
    kill "$WATCHER_PID" 2>/dev/null || true
    wait "$WATCHER_PID" 2>/dev/null || true
  fi
  if [[ -n "$FEX_PID" ]] && kill -0 "$FEX_PID" 2>/dev/null; then
    kill -INT "$FEX_PID" 2>/dev/null || true
    wait "$FEX_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT INT TERM

# Start FEX SHM monitor when --fex-stats is enabled
if [[ "$MODE" == "diag" ]] && (( ENABLE_FEX_STATS == 1 )); then
  python3 "$SCRIPT_DIR/fex-stats.py" \
    --match "$EXE_FILENAME" \
    --interval 1.0 \
    --wait-timeout 90 \
    --out "$SESSION_DIR/fex_stats.json" \
    > "$SESSION_DIR/fex_stats.log" 2>&1 &
  FEX_PID=$!
fi

# Optional watcher for xctrace / auto-gputrace / duration timeout
if [[ -n "$XCTRACE_TEMPLATE" ]] || (( CAPTURE_AT > 0 )) || (( DURATION > 0 )); then
  (
    game_pid=""
    for _ in {1..180}; do
      game_pid="$(ps -axo pid=,command= | grep -iF "$EXE_FILENAME" | grep -vE "bench-session|fex-stats|start /wait|grep" | awk '{print $1}' | tail -n 1 || true)"
      [[ -n "$game_pid" ]] && break
      sleep 1
    done
    if [[ -z "$game_pid" ]]; then
      echo "[watcher] Game PID for $EXE_FILENAME did not appear within 120s" >&2
      exit 0
    fi
    echo "[watcher] Detected $EXE_FILENAME PID=$game_pid"

    if (( CAPTURE_AT > 0 )) && [[ "$MODE" == "gputrace" ]]; then
      (
        sleep "$CAPTURE_AT"
        if kill -0 "$game_pid" 2>/dev/null; then
          echo "[watcher] Triggering .gputrace capture at +${CAPTURE_AT}s -> $SESSION_DIR/cap_trigger"
          touch "$SESSION_DIR/cap_trigger"
        fi
      ) &
    fi

    if [[ -n "$XCTRACE_TEMPLATE" ]]; then
      sleep "$XCTRACE_DELAY"
      if kill -0 "$game_pid" 2>/dev/null; then
        echo "[watcher] Recording xctrace ($XCTRACE_TEMPLATE) on PID=$game_pid for ${XCTRACE_DURATION}s..."
        xcrun xctrace record \
          --template "$XCTRACE_TEMPLATE" \
          --attach "$game_pid" \
          --time-limit "${XCTRACE_DURATION}s" \
          --output "$SESSION_DIR/trace.trace" \
          --no-prompt \
          > "$SESSION_DIR/xctrace.log" 2>&1 || true
        echo "[watcher] xctrace finished -> $SESSION_DIR/trace.trace"
      fi
    fi

    if (( DURATION > 0 )); then
      sleep "$DURATION"
      if [[ -x "$RUNTIME_ROOT/bin/wineserver" ]]; then
        echo "[watcher] Duration ${DURATION}s reached; stopping prefix gracefully..."
        WINEPREFIX="$PREFIX_PATH" "$WINE_BIN" wineboot --end-session --shutdown >/dev/null 2>&1 || true
        sleep 3
        WINEPREFIX="$PREFIX_PATH" "$RUNTIME_ROOT/bin/wineserver" -k >/dev/null 2>&1 || true
      fi
    fi
  ) &
  WATCHER_PID=$!
fi

# Launch game and stream timestamped log to game.log + stdout
(
  cd "$EXE_DIR"
  env "${ENV_ARGS[@]}" "$WINE_BIN" start /wait /unix "$EXE_PATH" "${EXTRA_ARGS[@]}" 2>&1
) | python3 -u -c '
import sys, time
out_path = sys.argv[1]
t0 = time.monotonic()
with open(out_path, "w", encoding="utf-8", buffering=1) as fh:
    for line in sys.stdin:
        ts = f"[{time.monotonic() - t0:7.2f}s] {line}"
        fh.write(ts)
        if any(tok in line for tok in ("[GPU_STATS", "[MEM_STATS", "[TOP_PASSES", "[Alloy]", "Mullion capture", "pipeline replay", "err:", "warn:")):
            sys.stdout.write(ts)
            sys.stdout.flush()
' "$SESSION_DIR/game.log"

cleanup
trap - EXIT INT TERM

echo ""
echo "==> Analyzing session: $SESSION_DIR"
python3 "$SCRIPT_DIR/analyze-session.py" --write "$SESSION_DIR"
