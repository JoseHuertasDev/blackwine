# tools/

Utilidades de verificación del repositorio. Los scripts de bootstrap, compilación y empaquetado del runtime viven en `scripts/`.

## `cleanroom/` — clean-room, licencias y portabilidad

| Script | Para qué |
|---|---|
| `tools/cleanroom/check.sh [--strict-sources]` | Gate del stack ADR 0001: verifica cero referencias a frameworks propietarios (`D3DMetal`), presencia de `app/LICENSE`, `app/NOTICE.md`, `sources.lock` y `Brewfile`, repos externos en `~/.blackwine/src/` limpios y pineados al SHA exacto, y ausencia de rutas `/Users/` en el runtime compilado. |

## `docs/` — integridad de documentación

| Script | Para qué |
|---|---|
| `tools/docs/links.py [--map \| --ref REV \| --new-since BASE]` | Verifica enlaces Markdown y rutas de código en los `.md`, detecta documentos huérfanos (`--orphans`) y valida que `## Estructura` de `CLAUDE.md` coincida con las carpetas de nivel 1 y 2 (`--map`). |
| `tools/docs/test_links.py` | Suite `unittest` para `tools/docs/links.py`. |
