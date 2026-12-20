# BlackWine

Capa de compatibilidad open source para correr software y juegos de Windows en macOS Apple Silicon (ARM64) a rendimiento nativo, sin Rosetta, sin VM y sin reinventar la rueda.

BlackWine se construye sobre el stack nativo ARM64 ([ADR 0001](docs/adr/0001-arquitectura-wine-arm64-fex.md)), mantiene forks públicos pineados en [`sources.lock`](sources.lock) y contribuye mejoras upstream:

- **Wine 12.0+ nativo ARM64 / ARM64EC** (`JoseHuertasDev/MetalSharp-Wine` rama `blackwine/wine`, upstream `metalsharp/MetalSharp-Wine`, LGPL-2.1+) con Wine Mono ARM64 (`11.3.0`), Retina/200 % DPI, ClearType, Apple Game Mode, loader empaquetado `wine.app` (`io.blackwine.loader`) y fixes de `winemac.drv` y apagado limpio.
- **FEX** (`libarm64ecfex.dll` / `libwow64fex.dll`, MIT; `JoseHuertasDev/MetalSharp-Wine` rama `blackwine/fex`, upstream `metalsharp/MetalSharp-Wine` / `FEX-Emu/FEX`) como traductor x86/x64 → ARM64 con Hardware TSO en Apple Silicon y cache AOT persistente en disco.
- **Mullion / DXMT** (LGPL-2.1+; `JoseHuertasDev/mullion` rama `main`, upstream `dttdrv/mullion`): motor DirectX 10/11/12 → Metal 4 (`MTL4`) / Metal 3.2 con ARM64EC nativo, optimizaciones propias (`airconv` thread-local/barriers, `BytecodeDigestMemo`, PSO sin `SV_Position`), MetalFX/FSR 3.1 (`ffxapi`), HDR BT.2408, `Evict`/`MakeResident`, Memory Keeper y métricas de sesión sin HUD (`BLACKWINE_METRICS_OUT`).
- **WineMetalGL** (LGPL-3.0, planificado post-v1.0) para OpenGL 1.0–4.6 y Direct3D 1–9 directo a Metal.
- **App macOS nativa (Swift 6, GPL-3.0)** bilingüe (EN/ES) en `app/` (`BlackWine.app` + `blackwinectl`) para abrir juegos y software de escritorio con doble clic o desde carpeta existente (con unos pocos helpers core adaptados de `FlakeIdea/alloy` y `libAlloyFrameGen*.dylib` opcional bajo GPL-3.0).

## Reglas del producto (no negociables)

1. **Construir sobre lo mejor que existe y mejorarlo.** Wine 12+ ARM64, FEX, Mullion/DXMT y WineMetalGL son la base. La ingeniería se enfoca en integrarlos, perfilar cuellos de botella reales y superarlos (Metal 4, SM 6.8, FEX AOT/cache persistente, UX).
2. **Sin Rosetta y sin VM con Windows adentro.** Stack nativo ARM64 desde el día 1 sobre macOS 27.0+.
3. **No apilar capas de traducción donde exista traducción directa.** Direct3D → Metal directo (Mullion/DXMT), OpenGL → Metal directo (WineMetalGL), DLLs del sistema y gráficos nativos en ARM64/ARM64EC, TSO por hardware de Apple Silicon.
4. **"Misma performance" (meta 1,0):** el programa rinde como en máquinas Windows equivalentes, y BlackWine apunta a superar a Alloy 3.0, CrossOver y MetalSharp. Los proyectos existentes son vara de medición, nunca techo.
5. **User friendly:** agregar una carpeta existente o descargar el `.exe`/`.msi`, doble clic y anda como una app de Mac (sin exponer prefijos, botellas, `csrutil` ni terminal al usuario final en builds de producción).
6. **Open source (GPL-3.0 / LGPL-2.1+ / LGPL-3.0 / MIT):** BlackWine es software libre y respeta las licencias de todos sus componentes (`app/` y `libAlloyFrameGen*` bajo GPL-3.0; Wine y Mullion/DXMT bajo LGPL-2.1+; WineMetalGL bajo LGPL-3.0; FEX y headers `ffx_api/` bajo MIT). Al distribuir, se entrega el código fuente correspondiente y se preserva la atribución (`app/NOTICE.md` y modal in-app); se contribuye upstream vía PRs atómicos desde nuestros forks públicos.
7. **Límites aceptados:** no se apunta a anti-trampas de kernel, drivers ni llaves USB. En producción firmada/notarizada se usa la capability pública `com.apple.developer.cross-architecture-support` mediante Provisioning Profile en `wine.app` (`io.blackwine.loader`). En compilaciones locales sin certificado Developer ID se mantiene `scripts/sign-local-loader.sh` solo para desarrollo.

## Estructura

- `.claude/skills/`: skills locales de diseño y estilo (`apple-design`, `caveman`, `frontend-design`, `ux-heuristics`).
- `.github/`: automatización, revisión y plantillas públicas del repositorio.
  - `.github/workflows/`: CI en GitHub Actions (`Cleanroom & Docs`, `Telemetry Worker Tests`, `Swift Build & Tests`).
  - `.github/ISSUE_TEMPLATE/`: formularios para reporte de bugs y compatibilidad de juegos.
- `app/`: aplicación nativa macOS Swift 6 bilingüe EN/ES (`BlackWine.app` + `blackwinectl`, GPL-3.0).
  - `app/Sources/`: módulos `BlackwineCore`, `BlackwineApp` y `BlackwineCLI`.
  - `app/Tests/`: tests unitarios (`BlackwineCoreTests`, `ProductionReadinessTests`).
- `assets/`: recursos gráficos del proyecto (`icon.svg`).
- `docs/`: documentación viva del stack actual.
  - `docs/adr/`: decisiones de arquitectura vigentes ([ADR 0001](docs/adr/0001-arquitectura-wine-arm64-fex.md)).
  - `docs/estado/`: estado actual del proyecto ([2026-12-17-estado-actual.md](docs/estado/2026-12-17-estado-actual.md)).
  - `docs/plan/`: planes vigentes por hitos ([0004-plan-wine-arm64.md](docs/plan/0004-plan-wine-arm64.md), [0005-plan-produccion.md](docs/plan/0005-plan-produccion.md), [0006-plan-performance-lab.md](docs/plan/0006-plan-performance-lab.md)).
  - `docs/specs/`: [Biblioteca](docs/specs/biblioteca.md), [instalación](docs/specs/fin-instalacion.md) y referencia técnica FEX HW TSO / AOT ([0030-fex-tso-aot.md](docs/specs/0030-fex-tso-aot.md)).
- `packaging/`: empaquetado de distribución para usuarios finales.
  - `packaging/homebrew/`: cask oficial de Homebrew (`packaging/homebrew/blackwine.rb`).
- `scripts/`: bootstrap clean-room (`bootstrap.sh`), compilación reproducible (`build-{wine,fex,dx12,app}.sh`), empaquetado portable (`bundle-runtime-libs.sh`, `package-runtime.sh`), release notarizado (`release.sh`) y pre-sembrado FEX (`fex-preseed-pdata.py`).
- `server/`: servicios backend del proyecto.
  - `server/telemetry/`: Cloudflare Worker + D1 para telemetría técnica anonimizada (`POST /v1/session`) y consulta para agentes (`/v1/admin/*`).
- `tests/dx12-smoke/`: pruebas de humo GPU D3D11/D3D12 (x64 y x86).
- `tools/`: utilidades de verificación y perfilado del repo.
  - `tools/cleanroom/`: gate clean-room, fronteras de licencia y portabilidad (`check.sh`).
  - `tools/docs/`: verificación determinista de enlaces y mapa de carpetas (`links.py`).
  - `tools/perf/`: Túnel de Viento y análisis empírico de performance (`bench-session.sh`, `fex-stats.py`, `analyze-session.py`).
- `sources.lock` y `Brewfile`: manifiestos pineados de forks públicos, Wine Mono ARM64, toolchains y dependencias Homebrew.
- `build/` y `dist/` (ignorados por git): salida local de `scripts/build-app.sh` (`build/BlackWine.app`) y artefactos de release (`dist/*.dmg`, `dist/*.zip`, `dist/runtime/`).
- `~/.blackwine/` (fuera del repo): workspace efímero y regenerable (`src`, `build`, `runtime`, `toolchain`, `downloads`, `logs`, `signing`). **Nunca dejar cambios propios sin commitear ni pushear a nuestros forks.**

## Convenciones

- **Upstream-first con forks públicos:** cualquier fix o mejora sobre `mullion`, `wine` o `fex` se commitea en una rama atómica de nuestro fork (`origin`) lista para PR a `upstream`, se integra en `main` para Mullion o en `blackwine/wine` y `blackwine/fex` para Wine y FEX, se pushea y se actualiza el commit en `sources.lock`.
- **Verificación antes de cerrar cambios:**
  - `cd app && swift test` y `zsh scripts/build-app.sh release` para cambios en `app/`.
  - `zsh scripts/bootstrap.sh --check && zsh tools/cleanroom/check.sh --strict-sources` antes de cerrar un hito o empaquetar.
  - `python3 tools/docs/links.py --map && python3 tools/docs/links.py` al tocar documentación.
- **Perfilado obligatorio con `xctrace` y `.gputrace`:** ante problemas de FPS, stutter, glitches visuales o rendimiento en juegos, **no iterar a ciegas con flags ni pseudo winetricks**. Capturar siempre trazas reales (`xctrace` Metal System Trace / Time Profiler y `.gputrace`), diagnosticar el cuello de botella o shader concreto (spills, splits de encoders, barreras, NaNs, stalls CPU/FEX), aplicar soluciones genéricas para todos los juegos sin bajar calidad gráfica, y respaldar cada mejora con medición antes/después en hardware real (Apple Silicon, macOS 27).
  - **Receta `.gputrace` en Mullion (no olvidar):**
    - `BLACKWINE_DISABLE_FRAMEGEN=1` es **obligatorio** con `MTL_CAPTURE_ENABLED=1` (Alloy FrameGen crashea en `encodePyramid → setTexture:atIndex:` con Metal Capture activo).
    - `MULLION_CAPTURE_EXECUTABLE` va **sin `.exe`** (ej. `Spider-Man`, porque `getExeBaseName()` quita `.exe`).
    - Usar `MTL_CAPTURE_ENABLED=1 MULLION_CAPTURE_PATH=/tmp/traces MULLION_CAPTURE_TRIGGER=/tmp/cap_trigger` (o `MULLION_CAPTURE_KEY=f10`) y confirmar `Mullion capture enabled` en el log.
- **Hitos siempre commiteados, trackeados y pusheados:** al cerrar cada hito o mejora verificada, subir todo a `origin` (fork correspondiente en `sources.lock`, actualización de `docs/estado/` y `docs/plan/`, y `main` de `blackwine`) y regenerar `/Applications/BlackWine.app` (`zsh scripts/build-app.sh release --embed-runtime`) cuando haya cambios de app o runtime.
- **Telemetría productiva (Cloudflare Worker + D1 en [`server/telemetry/`](server/telemetry/README.md)):**
  - **Compilar la app con telemetría activa:** exportar `BLACKWINE_TELEMETRY_URL=https://blackwine-telemetry.blackwine.workers.dev` antes de correr `scripts/build-app.sh` o `scripts/release.sh` (sin esa variable, los builds desde fuente no envían telemetría).
  - **Redesplegar el Worker o cambios de esquema:** desde `server/telemetry/`, correr `npx wrangler deploy` (requiere `CLOUDFLARE_API_TOKEN` con permisos `Workers Scripts:Edit` y `D1:Edit`, o `wrangler login`); si cambia `schema.sql`, aplicar `npx wrangler d1 execute blackwine-telemetry --remote --file=schema.sql`. Mantener siempre `[observability] enabled = false` en [`wrangler.toml`](server/telemetry/wrangler.toml) y nunca commitear tokens ni `ADMIN_TOKEN`.
  - **Consultar reportes (`/v1/admin/crashes`, `/v1/admin/perf`, `/v1/admin/sessions/:id`):** autenticar con `Authorization: Bearer <ADMIN_TOKEN>` (guardado localmente fuera del repo en `~/.blackwine/telemetry-admin-token`). Usar `node` / `URLSession` (el `curl` del sistema con LibreSSL antiguo puede fallar el handshake TLS contra `*.workers.dev`).
