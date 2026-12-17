# Estado actual — blackwine (2026-12-17)

Estado consolidado sobre `main` para el stack **Wine 12 ARM64 + FEX + Mullion/DXMT Metal 4 + Swift 6** ([ADR 0001](../adr/0001-arquitectura-wine-arm64-fex.md)).

## 1. Stack activo (0 % Rosetta 2, Apple M1 16 GB, macOS 27.2.1)

- **Repo orquestador (`JoseHuertasDev/blackwine`):** `app/` (Swift 6), `scripts/`, `sources.lock`, `Brewfile`, `tests/dx12-smoke/`, `tools/{cleanroom,docs}/`, `docs/`.
- **Forks públicos pineados en [`sources.lock`](../../sources.lock) y validados con [`tools/cleanroom/check.sh`](../../tools/cleanroom/check.sh):**
  - `JoseHuertasDev/MetalSharp-Wine` rama `blackwine/wine` (`ec6a99c1b7`): Wine 12 ARM64/ARM64EC/WoW64 con fixes de `server/thread.c` (`inflight_ports`), ClearType, Game Mode, supresión de Dock para helpers, activación de ventanas macOS, apagado limpio y fixes de `winemac.drv` (custom titlebar sin traffic lights solapados, scroll de trackpad y ventana borderless fullscreen).
  - `JoseHuertasDev/MetalSharp-Wine` rama `blackwine/fex` (`c2e74d8290`): FEX con Hardware TSO (`thread_set_x86_64_compat(1)` por hilo), AOT `CodeCache` reparado (`ComputeConfigId` XXH3, flush en `ProcessTerm`, `PAGE_READONLY` en `LoadAOTImages`, exclusión de DLLs híbridas ARM64X/CHPE y validación de `FileId` en disco), `FEXOfflineCompiler{64,32}.exe` y pre-sembrado `.pdata` ([`scripts/fex-preseed-pdata.py`](../../scripts/fex-preseed-pdata.py)).
  - `JoseHuertasDev/mullion` rama `blackwine` (`76d7604185`): Mullion `v0.5.1` (Metal 4 / SM 6.8 / RT 1.1 / Mesh Tier 1) + optimizaciones `airconv` / `BytecodeDigestMemo` + ports Alloy 3.0.1 (`ffxapi` FSR 3.1 → MetalFX, HDR BT.2408, `WMTMemoryKeeper`, `dxgi.maxFrameLatency`) + PSO sin `SV_Position`, `Evict`/`MakeResident`, memory cap, GS instance packing, Clear folding, Compute barrier dedup, serial compute heuristic, DSV read-only pass merging, VRAM budget / `DEVICE_REMOVED` teardown, pipeline replay, `DiscardResource+Clear` folding, especialización `LateSamplers` con resolución segura en `ExecuteCommandLists` (-99,4 % spills pesados de shader), `CopyBufferRegion <= 256 B` inline en Compute, `start_stamps` diferidos sin Blit dummy, coalescing `Compute → Compute` en Metal 3 con barreras seguras por grupo, sanitizador `cs_sanitize_upscale_color` de `NaN`/`Inf` antes de `MTLFXTemporalScaler` (evita bloques negros crecientes por propagación de `NaN` en el historial de MetalFX) y clave de shader cache / `ID3D12PipelineLibrary` basada en el modelo de GPU (`GetGPUModel()`, upstream `#621`) en lugar de `registryID()` para que la cache sobreviva reinicios de macOS.
  - `FlakeIdea/alloy` (`v3.0.1` @ `11e03603ba`): sin fork propio; usado únicamente para compilar `libAlloyFrameGen{,Core}.dylib` (GPL-3.0 separado) y por atribución de unos pocos helpers core en `app/Sources/BlackwineCore/`.
  - **Wine Mono ARM64 (`11.3.0`):** descargado en bootstrap con enlace de compatibilidad `11.3.99` y empaquetado en el runtime.
- **Reproducibilidad y portabilidad (`Brewfile` + `scripts/`):**
  - [`scripts/bootstrap.sh`](../../scripts/bootstrap.sh) + [`Brewfile`](../../Brewfile): instala dependencias Homebrew, descarga `llvm-mingw 20261020`, compila LLVM 15.0.7 ARM64 estático, descarga Wine Mono ARM64 y sincroniza los forks pineados.
  - [`scripts/bundle-runtime-libs.sh`](../../scripts/bundle-runtime-libs.sh) + [`scripts/build-app.sh`](../../scripts/build-app.sh) `--embed-runtime`: empaqueta el runtime autocontenido con `@loader_path` / `@rpath` y 0 referencias a `/opt/homebrew` o `/Users/`.
- **`blackwine.app` (Swift 6, GPL-3.0):**
  - UI propia Obsidian & Wine en `app/Sources/BlackwineApp` (`LibraryView`, `AppDetailView`, `InstallSheet`, `SettingsView`, `DesignSystem`) + `BlackwineCore` + `BlackwineCLI` (`blackwinectl`).
  - Soporta doble clic `.exe`/`.msi`, clasificación instalador vs portable, preservación de `.lnk` (priorizando Desktop y excluyendo argumentos auxiliares como `-recovery`), `PEIconExtractor`, lanzadores en `~/Applications/blackwine/`, `FEXAOTService`, modo Retina + 200 % DPI y ClearType por defecto, Game Mode, auto-tuning automático en Apple M1/M2/M3 (Metal 3 + shaders + FSR 3.1 → MetalFX Temporal), Alloy Frame Generation activo por defecto para juegos (`BLACKWINE_DISABLE_FRAMEGEN=1` / `ALLOY_FRAMEGEN=0` solo para debug), apagado limpio de procesos Wine huérfanos y esquemas URL de launchers (incl. EA App).
- **Resultados medidos recientes (Apple M1, macOS 27.2.1):**
  - `7z.exe` x64 (`b 1 -md21`): `-mmt4` `5.658 MIPS` → `15.661 MIPS` (2,77×); arranque en frío `965,4 ms` → `340,1 ms` (2,84×).
  - [`tests/dx12-smoke/`](../../tests/dx12-smoke/): D3D12 `FL=12_2`, `SM=6.8`, `ffxCreateContext -> MetalFX: rc=0`, D3D11 x64/x86 PASS; GravityMark 1.90 (`-d3d12`): `144/144` PSOs sin error, carga en `6,8 s`.
  - *Marvel's Spider-Man Remastered* (preset **Alto**, 1440×900, MetalFX Temporal + Alloy FrameGen, perfilado `xctrace` Metal System Trace en M1 8-core): de ~18–20 FPS iniciales a **48–62 FPS** (spills `>= 500 B/thread` `-99,4 %`, cortes `Compute → Compute` `-92,6 %`, `Compute → Blit` `-80,5 %`, GPU busy `78,0 % → 84,9 %`, `0` frames dropeados).

## 2. Pendientes técnicos vigentes

1. **Estabilidad y rendimiento en juegos AAA DX12:** perfilar y depurar títulos reales (incl. *Exodus*, *Hogwarts Legacy*, *Spider-Man*, *F1*) y continuar mejoras en `mullion` / `wine` / `fex`.
2. **Integrar `WineMetalGL` (LGPL-3.0):** soporte directo OpenGL 1.0–4.6 y Direct3D 1–9 → Metal (Hito 2).
3. **Validar `blackwine.app --embed-runtime` en una Mac limpia sin Homebrew.**
4. **Abrir PRs upstream** en `dttdrv/mullion`, `metalsharp/MetalSharp-Wine` y `FEX-Emu/FEX` cuando corresponda.
