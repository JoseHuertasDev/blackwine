# blackwine

Capa de compatibilidad **open source** para correr software y juegos de Windows en macOS Apple Silicon (ARM64) a rendimiento nativo: **sin Rosetta, sin VM y sin reinventar la rueda**.

blackwine se construye sobre el stack nativo ARM64 ([ADR 0001](docs/adr/0001-arquitectura-wine-arm64-fex.md)), mantiene forks públicos limpios pineados en [`sources.lock`](sources.lock) y contribuye mejoras upstream:

- **Wine 12.0+ nativo ARM64 / ARM64EC** (`JoseHuertasDev/MetalSharp-Wine` rama `blackwine/wine`, upstream `metalsharp/MetalSharp-Wine`, LGPL-2.1+) con Wine Mono ARM64 (`11.3.0`), Retina/200 % DPI, ClearType, Apple Game Mode y fixes de `winemac.drv` y apagado limpio.
- **FEX** (`libarm64ecfex.dll` / `libwow64fex.dll`, MIT; `JoseHuertasDev/MetalSharp-Wine` rama `blackwine/fex`, upstream `metalsharp/MetalSharp-Wine` / `FEX-Emu/FEX`) como traductor x86/x64 → ARM64 con Hardware TSO en Apple Silicon y cache AOT persistente en disco.
- **Mullion / DXMT** (LGPL-2.1+; `JoseHuertasDev/mullion` rama `blackwine`, upstream `dttdrv/mullion`): motor DirectX 10/11/12 → **Metal 4 (`MTL4`) / Metal 3.2** con ARM64EC nativo, optimizaciones propias (`airconv` thread-local/barriers, `BytecodeDigestMemo`, PSO sin `SV_Position`), MetalFX/FSR 3.1 (`ffxapi`), HDR BT.2408, `Evict`/`MakeResident` y Memory Keeper.
- **WineMetalGL** (LGPL-3.0, planificado en Hito 2) para OpenGL 1.0–4.6 y Direct3D 1–9 directo a Metal.
- **App macOS nativa (Swift 6, GPL-3.0)** propia en `app/` (`blackwine.app` + `blackwinectl`) para experiencia de doble clic en juegos y software de escritorio (con unos pocos helpers core adaptados de `FlakeIdea/alloy` y `libAlloyFrameGen*.dylib` opcional bajo GPL-3.0).

## Reglas del producto (no negociables)

1. **Construir sobre lo mejor que existe y mejorarlo.** Wine 12+ ARM64, FEX, Mullion/DXMT y WineMetalGL son la base estructural. La ingeniería se enfoca en integrarlos, perfilar cuellos de botella reales y superarlos (Metal 4, SM 6.8, FEX AOT/cache persistente, UX superior).
2. **Sin Rosetta y sin VM con Windows adentro.** Stack 100 % nativo ARM64 desde el día 1 sobre macOS 27+.
3. **No apilar capas de traducción donde exista traducción directa.** Direct3D → Metal directo (Mullion/DXMT), OpenGL → Metal directo (WineMetalGL), DLLs del sistema y gráficos nativos en ARM64/ARM64EC, TSO por hardware de Apple Silicon.
4. **"Misma performance" (meta 1,0):** el programa rinde como en máquinas Windows equivalentes, y blackwine apunta a superar a Alloy 3.0, CrossOver y MetalSharp. Los proyectos existentes son vara de medición, nunca techo.
5. **User friendly:** descargar el `.exe`/`.msi` o juego, doble clic y anda como una app de Mac (sin exponer prefijos, botellas ni terminal al usuario final).
6. **Open source (GPL-3.0 / LGPL-2.1+ / LGPL-3.0 / MIT):** blackwine es software libre y respeta las licencias de todos sus componentes (`app/` y `libAlloyFrameGen*` bajo GPL-3.0; Wine y Mullion/DXMT bajo LGPL-2.1+; WineMetalGL bajo LGPL-3.0; FEX y headers `ffx_api/` bajo MIT). Al distribuir, se entrega el código fuente correspondiente y se preserva la atribución; se contribuye upstream vía PRs atómicos desde nuestros forks públicos.
7. **Límites aceptados:** no se apunta a anti-trampas de kernel, drivers ni llaves USB. En desarrollo local sobre macOS 27, se acepta `csrutil disable` / `amfi_get_out_of_my_way=1` (o `--without debug`) para el entitlement `com.apple.developer.cross-architecture-support` mientras no exista perfil firmado de Apple para distribución.

## Estructura

- `.claude/skills/`: skills locales de diseño y estilo (`apple-design`, `caveman`, `frontend-design`, `ux-heuristics`).
- `app/`: aplicación nativa macOS Swift 6 (`blackwine.app` + `blackwinectl`, GPL-3.0).
  - `app/Sources/`: módulos `BlackwineCore`, `BlackwineApp` y `BlackwineCLI`.
  - `app/Tests/`: tests unitarios (`BlackwineCoreTests`).
- `assets/`: recursos gráficos del proyecto (`icon.svg`).
- `docs/`: documentación viva del stack actual.
  - `docs/adr/`: decisiones de arquitectura vigentes ([ADR 0001](docs/adr/0001-arquitectura-wine-arm64-fex.md)).
  - `docs/estado/`: estado actual del proyecto ([2026-12-17-estado-actual.md](docs/estado/2026-12-17-estado-actual.md)).
  - `docs/plan/`: plan vigente por hitos ([0004-plan-wine-arm64.md](docs/plan/0004-plan-wine-arm64.md)).
  - `docs/specs/`: referencia técnica FEX HW TSO / AOT ([0030-fex-tso-aot.md](docs/specs/0030-fex-tso-aot.md)).
- `scripts/`: bootstrap clean-room (`bootstrap.sh`), compilación reproducible (`build-{wine,fex,dx12,app}.sh`), empaquetado portable (`bundle-runtime-libs.sh`) y pre-sembrado FEX (`fex-preseed-pdata.py`).
- `tests/dx12-smoke/`: pruebas de humo GPU D3D11/D3D12 (x64 y x86).
- `tools/`: utilidades de verificación del repo.
  - `tools/cleanroom/`: gate clean-room, fronteras de licencia y portabilidad (`check.sh`).
  - `tools/docs/`: verificación determinista de enlaces y mapa de carpetas (`links.py`).
- `sources.lock` y `Brewfile`: manifiestos pineados de forks públicos, Wine Mono ARM64, toolchains y dependencias Homebrew.
- `build/` (ignorado por git): salida local de `scripts/build-app.sh` (`build/blackwine.app`).
- `~/.blackwine/` (fuera del repo): workspace efímero y regenerable (`src`, `build`, `runtime`, `toolchain`, `downloads`, `logs`). **Nunca dejar cambios propios sin commitear ni pushear a nuestros forks.**

## Convenciones

- **Upstream-first con forks públicos:** cualquier fix o mejora sobre `mullion`, `wine` o `fex` se commitea en una rama atómica de nuestro fork (`origin`) lista para PR a `upstream`, se integra en nuestra rama `blackwine*`, se pushea y se actualiza el commit en `sources.lock`.
- **Verificación antes de cerrar cambios:**
  - `cd app && swift test` y `zsh scripts/build-app.sh release` para cambios en `app/`.
  - `zsh scripts/bootstrap.sh --check && zsh tools/cleanroom/check.sh --strict-sources` antes de cerrar un hito o empaquetar.
  - `python3 tools/docs/links.py --map && python3 tools/docs/links.py` al tocar documentación.
- **Perfilado obligatorio con `xctrace` y `.gputrace`:** ante problemas de FPS, stutter, glitches visuales o rendimiento en juegos, **no iterar a ciegas con flags ni pseudo winetricks**. Capturar siempre trazas reales (`xctrace` Metal System Trace / Time Profiler y `.gputrace`), diagnosticar el cuello de botella o shader concreto (spills, splits de encoders, barreras, NaNs, stalls CPU/FEX), aplicar soluciones genéricas para todos los juegos sin bajar calidad gráfica, y respaldar cada mejora con medición antes/después en hardware real (Apple Silicon, macOS 27).
  - **Receta `.gputrace` en Mullion (no olvidar):**
    - `BLACKWINE_DISABLE_FRAMEGEN=1` es **obligatorio** con `MTL_CAPTURE_ENABLED=1` (Alloy FrameGen crashea en `encodePyramid → setTexture:atIndex:` con Metal Capture activo).
    - `MULLION_CAPTURE_EXECUTABLE` va **sin `.exe`** (ej. `Spider-Man`, porque `getExeBaseName()` quita `.exe`).
    - Usar `MTL_CAPTURE_ENABLED=1 MULLION_CAPTURE_PATH=/tmp/traces MULLION_CAPTURE_TRIGGER=/tmp/cap_trigger` (o `MULLION_CAPTURE_KEY=f10`) y confirmar `Mullion capture enabled` en el log.
- **Hitos siempre commiteados, trackeados y pusheados:** al cerrar cada hito o mejora verificada, subir todo a `origin` (fork correspondiente en `sources.lock`, actualización de `docs/estado/` y `docs/plan/`, y `main` de `blackwine`) y regenerar `/Applications/blackwine.app` (`zsh scripts/build-app.sh release --embed-runtime`) cuando haya cambios de app o runtime.
