# Plan 0004 — blackwine sobre Wine 12 ARM64 + FEX + Mullion/DXMT Metal 4

- **Actualizado:** 17-dic-2026
- **Base arquitectónica:** [ADR 0001](../adr/0001-arquitectura-wine-arm64-fex.md)
- **Hardware de desarrollo actual:** Apple M1 (16 GB), macOS 27.2.1 (`arm64`), Xcode 27.2, SIP deshabilitado + `amfi_get_out_of_my_way=1`.

---

## Objetivo general

Construir la mejor capa open source de compatibilidad Windows en Apple Silicon **sin Rosetta**:
- **Más rápida que Alloy 3.0, CrossOver y MetalSharp** (Wine 12 nativo ARM64 + FEX con HW TSO/AOT + `JoseHuertasDev/mullion` con Metal 4, SM 6.8, RT 1.1, Mesh Tier 1 y MetalFX/FG/Direct Display).
- **Más usable que los builds técnicos de Wine ARM64** (`blackwine.app` en Swift 6, doble clic `.exe`/`.msi` en macOS sin exponer prefijos ni terminal).
- **100 % reproducible y clean-room** (forks públicos pineados en [`sources.lock`](../../sources.lock), [`Brewfile`](../../Brewfile), [`scripts/bootstrap.sh`](../../scripts/bootstrap.sh), portabilidad `@rpath` y cero artefactos propietarios).

---

## Hito 0 — Entorno y fuentes reproducibles (VERDE)

- [x] Instalar `llvm-mingw-20261020-ucrt-macos-universal` y `llvm-15.0.7` estático ARM64 en `~/.blackwine/toolchain/`, más Wine Mono ARM64 (`11.3.0` con compat `11.3.99`).
- [x] Pinear dependencias de build macOS en [`Brewfile`](../../Brewfile) (`bison`, `ccache`, `cmake`, `flex`, `freetype`, `gettext`, `gnutls`, `meson`, `ninja`, `pkgconf`, `sdl2-compat`).
- [x] Pinear forks públicos y fuentes en [`sources.lock`](../../sources.lock):
  - `wine` (`JoseHuertasDev/MetalSharp-Wine` rama `blackwine/wine` @ `ec6a99c1b7`)
  - `fex` (`JoseHuertasDev/MetalSharp-Wine` rama `blackwine/fex` @ `3ffbbf54ba`)
  - `mullion` (`JoseHuertasDev/mullion` rama `blackwine` @ `ad028c9994`)
  - `alloy` (`FlakeIdea/alloy` `v3.0.1` @ `11e03603ba`, para `libAlloyFrameGen*.dylib`)
- [x] Crear [`scripts/bootstrap.sh`](../../scripts/bootstrap.sh) + scripts de build en `scripts/` y validar con `zsh scripts/bootstrap.sh --check`.

---

## Hito 1 — Wine 12.0 ARM64 + FEX corriendo software Windows real sin Rosetta (VERDE)

- [x] Compilar **Wine 12 ARM64 + ARM64EC + WoW64** (`--enable-archs=arm64ec,aarch64,i386`) + fixes en `server/thread.c`, `winemac.drv` (custom titlebar, trackpad scroll, activación de ventanas), ClearType, Retina/200 % DPI, Game Mode, supresión de Dock para helpers y apagado limpio.
- [x] Compilar **FEX** (`libarm64ecfex.dll`, `libwow64fex.dll`, `libarm64ecfex.so`, `libwow64fex.so` con `@rpath`) e integrarlo en `~/.blackwine/runtime`.
- [x] Activar **Hardware TSO de Apple Silicon** (`thread_set_x86_64_compat(1)` por hilo en ARM64EC y WoW64).
- [x] **Verificado en Apple M1 (0 % Rosetta):** `wineboot.exe`, `7z.exe` (`5.658 MIPS` SW TSO → `15.237 MIPS` HW TSO, **2,69×**), `7zFM.exe`, `notepad++.exe` y launchers modernos (incl. EA App).
- [ ] Continuar portando o ajustando parches macOS en `wine` según hallazgos en juegos AAA y apps de escritorio.

---

## Hito 2 — Motor gráfico Mullion/DXMT + WineMetalGL (D3D10/11/12 VERDE; falta WineMetalGL y juegos AAA)

- [x] Adoptar `dttdrv/mullion` (`v0.5.1`) en `JoseHuertasDev/mullion` (`blackwine`) como base ARM64X/i386 + `winemetal.so` con **Metal 4 (`MTL4`)**, **SM 6.8**, **RT 1.1**, **Mesh/AS Tier 1** (`scripts/build-dx12.sh`).
- [x] Portar optimizaciones `airconv` (`ThreadLocalPassPipelines`, elisión BFS de `simdgroup_implicit_membarrier`) y `BytecodeDigestMemo` 64 MiB.
- [x] Integrar mejoras de `dxmt-alloy` (`amd_fidelityfx_dx12.dll` FSR 3.1 → MetalFX, HDR10 100 nits + BT.2408 + Direct Display `BGR10A2Unorm`, `dxgi.maxFrameLatency`, `WMTMemoryKeeper`) y `libAlloyFrameGen{,Core}.dylib` (GPL-3.0 separado).
- [x] Sumar fixes D3D12 en `mullion`: PSO sin `SV_Position`, `Evict`/`MakeResident`, memory cap, GS instance packing, Clear folding, Compute barrier dedup, serial compute heuristic, DSV read-only pass merging, especialización `LateSamplers` con resolución en `ExecuteCommandLists`, `CopyBufferRegion <= 256 B` inline en Compute, `start_stamps` diferidos y coalescing `Compute → Compute` en Metal 3.
- [x] Smoke GPU real en Apple M1 (`tests/dx12-smoke/`): D3D12 `FL=12_2`, `SM=6.8`, `ffxCreateContext(UPSCALE -> MetalFX): rc=0`, D3D11 `FL=11_1` (x64) y `FL=11_0` (x86) PASS; GravityMark (`-d3d12`) `144/144` PSOs sin error; *Spider-Man Remastered* (Alto, 1440×900, M1 8-core): **48–62 FPS** con MetalFX + Alloy FrameGen (`-99,4 %` spills `>= 500 B`, `-92,6 %` splits `C→C`).
- [ ] Integrar `WineMetalGL` (LGPL-3.0) como `opengl32` builtin para OpenGL 1.0–4.6 y Direct3D 1–9 → Metal directo.
- [ ] Medición comparativa y depuración en juegos AAA reales contra Alloy 3.0.1 y CrossOver.

---

## Hito 3 — FEX en Apple Silicon: Hardware TSO + cache AOT persistente (VERDE)

- [x] Reparar AOT `CodeCache` (`ComputeConfigId` XXH3, flush en `ProcessTerm`/`BTCpuProcessTerm`, `PAGE_READONLY` en `LoadAOTImages`, `_environ` + HW TSO + `JITWriteProtect` en `FEXOfflineCompiler{64,32}.exe`).
- [x] Implementar pre-sembrado estático desde `.pdata` de PE64 (`scripts/fex-preseed-pdata.py`).
- [x] Medido en `7z.exe` x64 (`b 1 -md21`, M1): `-mmt4` **`15.661 MIPS` (`31,12 s`, 2,77× vs SW TSO)**; arranque en frío `965,4 ms` → **`340,1 ms` (2,84× más rápido)**.
- [ ] Perfilado en juegos AAA reales (cruces ARM64EC ↔ x64, compile stutter remanente en UE/DX12, optimizaciones AVX/SSE upstreamables a `FEX-Emu/FEX`).

---

## Hito 4 — App macOS nativa `blackwine.app` (Swift 6, GPL-3.0) (OPERATIVA; en pulido UX)

- [x] Desarrollar paquete Swift 6 propio en `app/` (`BlackwineCore`, `BlackwineApp`, `BlackwineCLI`, `BlackwineCoreTests`), UI Obsidian & Wine sin Rosetta, sin D3DMetal y sin endpoints externos de terceros (conservando solo algunos helpers core adaptados de Alloy bajo GPL-3.0).
- [x] Implementar instalación doble clic `.exe`/`.msi`, clasificación instalador vs portable, preservación de `.lnk` (Desktop y Start Menu, excluyendo flags auxiliares como `-recovery`), `HostIntegration` (`localhost → 127.0.0.1` + esquemas URL para launchers), `PEIconExtractor`, `MacAppShortcutGenerator`, `FEXAOTService`, Retina/ClearType/Game Mode por defecto y apagado limpio de procesos Wine.
- [x] Empaquetado `--embed-runtime` con Wine Mono ARM64 y [`scripts/bundle-runtime-libs.sh`](../../scripts/bundle-runtime-libs.sh) (0 referencias a `/opt/homebrew` o `/Users/`).
- [ ] Validar `blackwine.app --embed-runtime` completo en una Mac limpia sin Homebrew y continuar pulido UX con juegos AAA.

---

## Hito 5 — Reproducibilidad clean-room y upstreaming (EN PROGRESO)

- [x] Forks públicos pineados en `sources.lock` y [`tools/cleanroom/check.sh`](../../tools/cleanroom/check.sh) actualizado al stack ADR 0001.
- [ ] **Abrir PRs upstream** (confirmando con el usuario) hacia `dttdrv/mullion`, `metalsharp/MetalSharp-Wine` y `FEX-Emu/FEX`.
