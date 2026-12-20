# Plan 0006: BlackWine Performance Lab (Observación y Medición Empírica)

- **Actualizado:** 18-dic-2026
- **Base técnica:** [ADR 0001](../adr/0001-arquitectura-wine-arm64-fex.md), [Plan 0005](0005-plan-produccion.md) y [FEX HW TSO / AOT](../specs/0030-fex-tso-aot.md)
- **Estado:** Activo (Fase 1 — Túnel de Viento implementado en [`tools/perf/`](../../tools/perf/bench-session.sh); listo para Fase 2 de radiografía multi-juego)

---

## Principios no negociables

1. **Cero parches por intuición:** ninguna optimización entra en `JoseHuertasDev/mullion`, `JoseHuertasDev/MetalSharp-Wine` (`blackwine/wine`, `blackwine/fex`) ni `BlackWine.app` sin evidencia medida antes.
2. **Gráficos altos intactos:** el objetivo es superar a CrossOver, Alloy y MetalSharp a igual preset gráfico y resolución, sin degradar calidad visual.
3. **Medición limpia vs instrumentada:** los números oficiales de FPS y frame-time se toman siempre en modo `clean` (`BLACKWINE_METRICS_OUT` únicamente); el diagnóstico se corre por separado en modo `diag` / `gputrace`.
4. **Regresión verificada Antes → Después:** todo cambio se valida en la misma escena fija (FPS avg, `1 % low`, `p95`, `stutters > 50 ms`, `gpu_ms/frame`, `encoders/frame`, RAM/VRAM) y se descarta si no mejora o degrada estabilidad.

---

## Fase 1 — Túnel de Viento (Observabilidad de las 5 Capas)

- [x] [`tools/perf/fex-stats.py`](../../tools/perf/fex-stats.py): lector en vivo de memoria compartida `fex-<pid>-stats` (`FEX_PROFILESTATS=1`) en macOS (`JIT ms`, tasa de hit `DiskCache` AOT, `SIGBUS`, `SMC`, `FloatFallback`, locks de `CodeCache`).
- [x] [`tools/perf/analyze-session.py`](../../tools/perf/analyze-session.py): correlaciona `metrics.json`, `game.log` (`[GPU_STATS]`, `[MEM_STATS]`, `[TOP_PASSES]`, `[FRAME_TRACE]`, `[Alloy]`, `pipeline replay`, tormentas de logs), `mullion-*.diag` (`MULLION_DIAG=profile`: thunks `winemetal` + timeline GPU/CPU) y `fex_stats.json` en `summary.json` + `report.md`, con comparativa `--compare <antes> <despues>`.
- [x] [`tools/perf/bench-session.sh`](../../tools/perf/bench-session.sh): runner reproducible con modos `clean`, `diag` (incl. `--mullion-profile` y `--xctrace`) y `gputrace` (fuerza `BLACKWINE_DISABLE_FRAMEGEN=1` + trigger `cap_trigger`), generando `meta.json` con hardware, energía y SHAs de los 4 repos.

---

## Fase 2 — Radiografía Empírica Multi-Juego (Presupuesto del Frame)

Para cada título de referencia (comenzando por *Marvel's Spider-Man Remastered* y sumando motores UE4/UE5, *GravityMark* y DX11), ejecutar 3 corridas reproducibles de 60 s en la misma escena con gráficos Altos:

1. **Corrida A (`--mode clean --no-framegen`):** baseline real del motor desnudo a 100 % resolución.
2. **Corrida B (escala interna 50 % / Ultra-Perf, `--no-framegen`):** separa matemáticamente **GPU-bound** vs **CPU / FEX / Wine-bound**.
3. **Corrida C (`--mode diag` + con/sin `--framegen` + `.gputrace`):** desglosa el **Presupuesto del Frame** en milisegundos reales:
   - GPU Render / Compute / Blit / Clear + Top-10 passes y encoder splits por frame.
   - GPU Upscaling (`ffxapi` MetalFX Temporal) y `AlloyFrameGenCore.m`.
   - Burbujas / idle de GPU y tiempo CPU en thunks `winemetal` (`MULLION_DIAG=profile`).
   - FEX JIT vs AOT `DiskCache`, `SIGBUS`/`SMC`/`FloatFallback` y locks (`FEX_PROFILESTATS=1`).
   - Correlación de cada stutter `> 50 ms` con `pso_compiles`, `MEM_STATS` eviction o I/O.

---

## Fase 3 — Campañas Dirigidas por el Cuello #1 del Presupuesto

El orden lo dicta exclusivamente el bloque más grande en milisegundos de Fase 2:

- **Campaña A (Mullion GPU & `airconv`):** `.gputrace` de los pases Top-5 → register spills / occupancy (`HoistLoadsPass`, `fp16`, `DXMT_TEMP_O2`, `MULLION_AIRCONV_SKIP`), bandwidth TBDR (`Memoryless` / `LoadAction` / `StoreAction`), fusión de encoders/barreras y `ExecuteIndirect`/ICBs.
- **Campaña B (Stutters, PSOs & RAM unificada 16 GB):** `MULLION_TRACE_SHADER=1` + `Game Memory` + `File Activity` → concurrencia/QoS de PSOs, `BinaryArchive`, presupuesto VRAM dinámico y pooling de buffers.
- **Campaña C (FEX ARM64EC/WoW64):** `FEX_PROFILESTATS=1` + `Time Profiler` + `CPU Counters` → cobertura real de AOT/`.pdata`, traps `SIGBUS`/`SMC`/`FloatFallback`, locks de CodeCache y codegen AVX/NEON.
- **Campaña D (Wine & puente `winemetal`):** `MULLION_DIAG=profile` + `System Trace` → batching de thunks PE↔Unix de mayor costo, QoS de hilos render/present en P-cores y `WINEMSYNC`.
- **Campaña E (MetalFX Temporal & `AlloyFrameGen`):** `.gputrace` de `AlloyFrameGenCore.m` y `MTLFXTemporalScaler` → bajar costo GPU del optical flow y definir política adaptativa según headroom real.

---

## Fases 4 y 5 — Perfiles por Silicio, Suite de Regresión y Upstream

- Reemplazar heurísticas binarias por perfiles medidos por chip/RAM (M1–M3 Base vs Pro/Max vs M4+), retroalimentados por la telemetría productiva (`/v1/admin/perf`).
- Mantener comparativas reproducibles (`analyze-session.py --compare`) frente a CrossOver / Alloy / MetalSharp y subir cada mejora probada en commits atómicos a nuestros forks pineados en [`sources.lock`](../../sources.lock).

## Seguimiento de Metal 3

- [x] Integrar el perfil de juegos para M1 a M3. Ver [resultados y límites de la beta 3](../estado/2026-12-20-metal3-fsr.md).
- [ ] Comparar sesiones largas con caché caliente y validar el perfil en hardware M2 y M3.

## Memoria y renderizado de la beta 7

- [x] Integrar los [cambios de Wine, FEX y Mullion](../estado/v0.1.0-beta.7.md) en los forks y fijar sus revisiones en el manifiesto.
- [x] Verificar los ocho casos de Mullion con [las pruebas de Metal](../../scripts/test-perf-metal.sh) y las [pruebas de ancho de banda](../../tools/perf/bandwidth/README.md).
- [ ] Comparar la misma escena y calidad en beta 6 y beta 7 con caché fría y caliente. Registrar memoria máxima, tiempos de cuadro p95 y p99, y duración de la preparación de pipelines.

## Teselación y presentación en Metal

- [x] Limitar la acumulación de trabajo en los pases de teselación grandes y agrupar parches triangulares pequeños compatibles. Ver [las mediciones en M1](../estado/2026-12-20-teselacion.md).
- [x] Activar la presentación espaciada en el perfil de juegos de M1 a M3, con anulación por aplicación.
- [ ] Comparar la respuesta de los controles, los intervalos entre cuadros y la estabilidad durante sesiones largas con y sin la espera adicional.
