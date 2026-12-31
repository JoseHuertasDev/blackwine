# tools/

Utilidades de verificación del repositorio. Los scripts de bootstrap, compilación y empaquetado del runtime viven en `scripts/`.

## Estructura

- `app/Sources/` y `app/Tests/` contienen la app, las herramientas de línea de comandos y sus pruebas.
- `assets/` contiene los recursos gráficos y `packaging/homebrew/` la distribución para Homebrew.
- `scripts/` reúne los scripts de compilación y publicación. Las notas de cada beta van en `docs/estado/`.
- `server/telemetry/` recibe los informes de rendimiento. `tests/dx12-smoke/` prueba el runtime gráfico.
- `tools/cleanroom/`, `tools/docs/`, `tools/perf/` y `tools/signoff/` verifican las fuentes, los enlaces, el rendimiento y el signoff local de CI.
- `.github/ISSUE_TEMPLATE/` y `.github/workflows/` definen los formularios y la integración continua.
- `.claude/skills/` contiene guías de desarrollo y `skills/blackwine/` empaqueta la guía multi-agente distribuida con la app.

## `cleanroom/` — clean-room, licencias y portabilidad

| Script | Para qué |
|---|---|
| `tools/cleanroom/check.sh [--repo-only \| --strict-sources]` | Gate del stack ADR 0001: verifica cero referencias a frameworks propietarios (`D3DMetal`), presencia de `app/LICENSE`, `app/NOTICE.md`, `sources.lock` y `Brewfile`, repos externos en `~/.blackwine/src/` limpios y pineados al SHA exacto (omitido con `--repo-only`), y ausencia de rutas `/Users/` en el runtime compilado. |

## `docs/` — integridad de documentación

| Script | Para qué |
|---|---|
| `tools/docs/links.py [--map \| --ref REV \| --new-since BASE]` | Verifica enlaces Markdown y rutas de código en los `.md`, detecta documentos huérfanos (`--orphans`) y valida que la sección Estructura de esta guía coincida con las carpetas de nivel 1 y 2 (`--map`). |
| `tools/docs/test_links.py` | Suite `unittest` para `tools/docs/links.py`. |

## `perf/` — Túnel de Viento y perfilado empírico

| Script | Para qué |
|---|---|
| `tools/perf/bench-session.sh` | Lanza un juego bajo el runtime ARM64 de BlackWine en modo `clean` (FPS oficial sin overhead), `diag` (`MULLION_GPU_STATS=1`, `FEX_PROFILESTATS=1`, opcional `MULLION_DIAG=profile` y `xctrace`) o `gputrace` (`MTL_CAPTURE_ENABLED=1` con `BLACKWINE_DISABLE_FRAMEGEN=1`) y guarda artefactos en `perf-runs/`. |
| `tools/perf/fex-stats.py` | Lector en vivo de la memoria compartida `fex-<pid>-stats` (`FEX_PROFILESTATS=1`): JIT ms, tasa de hit AOT en disco, `SIGBUS`, `SMC`, `FloatFallback` y locks de `CodeCache`. |
| `tools/perf/analyze-session.py` | Correlaciona `metrics.json`, `game.log`, `mullion-*.diag` y `fex_stats.json` para generar el Presupuesto del Frame (`summary.json` + `report.md`) y comparativas Antes vs Después (`--compare`). |
| `tools/perf/bandwidth/run.py` | Suite M1–M4 de ancho de banda unificado (CPU/GPU STREAM FP32 y barrido de copia CPU en DRAM fría/caliente basada en `arXiv:2502.05317v2`) y calibración sin umbrales inventados para Mullion. |

## `signoff/` — CI local y commit status en GitHub

| Script | Para qué |
|---|---|
| `scripts/signoff.sh` | Punto de entrada que invoca `tools/signoff/signoff.py`: ejecuta la suite local (`cleanroom`, `docs`, `scripts`, `telemetry`, `swift`) y publica el commit status `signoff` en GitHub vía `gh api` (compatible con `basecamp/gh-signoff`). Uso obligatorio para agentes en PRs documentado en [AGENTS.md](../AGENTS.md). |
| `tools/signoff/signoff.py` | CLI de CI local y signoff (`sign`, `run`, `status`, `fail`, `protection show\|apply`). Exige árbol limpio y commit pusheado antes de firmar; soporta `--push`, `--strict-sources` y `--dry-run`. |
| `tools/signoff/test_signoff.py` | Suite `unittest` para `tools/signoff/signoff.py`. |
