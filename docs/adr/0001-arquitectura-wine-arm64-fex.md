# ADR 0001 — Arquitectura nativa ARM64: Wine 12 + FEX + Mullion/DXMT + Swift 6

- **Estado:** **ACEPTADO** (16-dic-2026).

---

## 1. Contexto

BlackWine ofrece una capa de compatibilidad open source para ejecutar aplicaciones y juegos de Windows en macOS Apple Silicon (ARM64) a rendimiento nativo, sin Rosetta 2 y sin máquinas virtuales:

1. **Wine 12.0+ nativo ARM64 para macOS 27+** con **ARM64EC + WoW64** permite ejecutar `wineserver`, el loader y las DLLs del sistema directamente en `aarch64-apple-darwin`, eliminando Rosetta 2.
2. **FEX (`FEX-2612.1`, MIT)** se integra en Wine ARM64 en macOS como `libarm64ecfex.dll` y `libwow64fex.dll`, aprovechando el soporte **Hardware TSO** de Apple Silicon y cache AOT persistente en disco.
3. **`dttdrv/mullion` (`v0.5.1`, LGPL-2.1+)** habilita traducción directa DirectX 10/11/12 → **Metal 4 (`MTL4`) / Metal 3.2** con ABI nativa **ARM64EC/ARM64X**, Shader Model 6.8, Ray Tracing 1.1 y Mesh Shaders Tier 1.
4. **`metalsharp/WineMetalGL` (LGPL-3.0)** cubre OpenGL 1.0–4.6 y Direct3D 1–9 directo a Metal (planificado post-v1.0).

---

## 2. Decisión arquitectónica

1. **Base de ejecución: Wine 12.0+ nativo ARM64 / ARM64EC + FEX (cero Rosetta).**
   - El host (`wineserver`, loader, DLLs Win32/NT, Mullion/DXMT y futuro WineMetalGL) compila y corre nativamente en `aarch64-apple-darwin` / `arm64ec`.
   - El código x86/x64 de las aplicaciones Windows corre bajo **FEX** (`libarm64ecfex.dll` y `libwow64fex.dll`) con Hardware TSO y precompilación/cache AOT persistente en disco.
   - Se incorporan fixes específicos de macOS en `wine` (Apple Game Mode, Retina/200 % DPI, ClearType, `winemac.drv`, supresión de Dock para helpers y apagado limpio).
   - En producción firmada y notarizada se usa la capability `com.apple.developer.cross-architecture-support` mediante Provisioning Profile embebido en `wine.app` (`io.blackwine.loader`).

2. **Motor gráfico: `JoseHuertasDev/mullion` (rama `blackwine`, LGPL-2.1+) sobre `dttdrv/mullion` (`v0.5.1`).**
   - Traducción directa D3D10/11/12 → Metal 4 / Metal 3.2 para Wine 12 ARM64EC/i386 (`winemetal.so`).
   - Optimizaciones propias en `airconv` (`ThreadLocalPassPipelines`, elisión BFS de `simdgroup_implicit_membarrier`, `BytecodeDigestMemo`), especialización `LateSamplers`, coalescing `Compute → Compute` en Metal 3, sanitizador `NaN`/`Inf` para MetalFX, clave de cache por modelo de GPU y fixes D3D12 (PSO sin `SV_Position`, `Evict`/`MakeResident`, presupuesto VRAM, `DiscardResource+Clear`).
   - Integración de AMD FSR 3.1 → Apple MetalFX (`amd_fidelityfx_dx12.dll`), HDR10 BT.2408 / Direct Display `BGR10A2Unorm`, `WMTMemoryKeeper`, colector de métricas sin HUD (`BLACKWINE_METRICS_OUT`) y `libAlloyFrameGen{,Core}.dylib` opcional bajo GPL-3.0.
   - Para OpenGL 1.0–4.6 y Direct3D 1–9 se planifica `WineMetalGL` (LGPL-3.0) post-v1.0.

3. **Experiencia de usuario: app nativa macOS (`app/`, Swift 6, GPL-3.0-or-later).**
   - `BlackWine.app` y `blackwinectl` en Swift 6 con interfaz bilingüe (EN/ES), instalación por doble clic `.exe`/`.msi`, importación de carpetas de juegos existentes sin mover archivos, extracción de íconos PE, lanzadores en `~/Applications/BlackWine/`, análisis de crashes y diagnóstico en vivo del hardware.

4. **Estrategia clean-room, licencias y reproducibilidad (`Fork-first + sources.lock + Upstream-first`).**
   - BlackWine es **100 % open source** y respeta las licencias de cada componente:
     - App macOS (`app/`) y módulo opcional `libAlloyFrameGen*`: **GPL-3.0-or-later**.
     - Wine y Mullion/DXMT: **LGPL-2.1-or-later**.
     - WineMetalGL: **LGPL-3.0**.
     - FEX y headers `ffx_api/`: **MIT**.
   - **Política clean-room estricta:** está prohibida cualquier derivación, ingeniería inversa o inclusión de código, headers o símbolos de software propietario de Apple (como `D3DMetal.framework`) o traductores de código cerrado.
   - `blackwine` (`JoseHuertasDev/blackwine`) actúa como repositorio orquestador (`app/`, `scripts/`, `server/`, `packaging/`, `sources.lock`, `Brewfile`, `tests/dx12-smoke/`, `docs/`).
   - Todo cambio sobre upstreams se mantiene en forks públicos limpios (`JoseHuertasDev/MetalSharp-Wine` ramas `blackwine/wine` y `blackwine/fex`; `JoseHuertasDev/mullion` rama `blackwine`), pineados por SHA en [`sources.lock`](../../sources.lock) y validados con `scripts/bootstrap.sh` + `tools/cleanroom/check.sh`.
   - Los binarios embebidos en `BlackWine.app` usan `@rpath` y empaquetan dependencias Homebrew vía `scripts/bundle-runtime-libs.sh`, sin rutas locales `/Users/` ni `/opt/homebrew/`.
