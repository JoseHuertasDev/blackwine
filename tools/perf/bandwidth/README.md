# BlackWine M1–M4 Unified Memory Bandwidth Suite (`07-bandwidth`)

Medición empírica de ancho de banda de memoria unificada y utilidades de copia CPU para Apple Silicon (M1–M4), basada en *Apple vs. Oranges: Evaluating the Apple Silicon M-Series SoCs for HPC Performance and Efficiency* (Hübner, Hu, Peng, Markidis — `arXiv:2502.05317v2`).

## Qué mide

1. **CPU STREAM FP32 (`Copy`, `Scale`, `Add`, `Triad`)**: barre `1..physical_cpu` hilos con buffers alineados a página de 16 KiB (`posix_memalign(16384)`), 10 repeticiones por defecto (Sección 3.1 y 4 del paper).
2. **GPU STREAM FP32 en Metal (MSL)**: kernels `Copy`, `Scale`, `Add`, `Triad` sobre memoria unificada zero-copy (`newBufferWithBytesNoCopy:` con `MTLResourceStorageModeShared`, página 16 KiB) y `MTLResourceStorageModePrivate`, 20 repeticiones por defecto, midiendo tanto tiempo GPU (`GPUEndTime - GPUStartTime`) como tiempo wall-clock.
3. **Barrido de copias CPU (4 KiB – 64 MiB)**: compara `memcpy` monohilo vs copias paralelas por chunks alineados a página con GCD (`dispatch_apply` en `2`, `P-cores` y `todos los cores`), tanto en **DRAM fría** (pool rotativo > L2, patrón real de staging/upload) como en caché caliente, más copia 2D strided/coalescida (texturas RGBA8 empaquetadas vs padding de 256 B).
4. **Calibración sin umbrales inventados**: calcula el cruce sostenido real medido en la máquina actual y opcionalmente emite variables de entorno (`--emit-env`) para la ruta de copia CPU de Mullion.

## Uso

```bash
# Corrida completa estilo paper (10 reps CPU / 20 reps GPU, 64 MiB por array)
python3 tools/perf/bandwidth/run.py

# Corrida rápida + exportación JSON/Markdown
python3 tools/perf/bandwidth/run.py --quick --out-json /tmp/bw.json --out-md /tmp/bw.md

# Emitir calibración medida en esta máquina para Mullion
eval "$(python3 tools/perf/bandwidth/run.py --emit-env)"

# Pruebas focalizadas
python3 -m unittest tools/perf/bandwidth/test_bandwidth.py
```

El runner compila `bw_bench.mm` en un directorio temporal privado que se elimina automáticamente al salir (sin artefactos persistentes en disco).

## Conexión con Mullion (`patches/mullion/07-bandwidth.patch`)

- **`src/winemetal/unix/cpu_copy.h` + `_MTLBuffer_updateContents` (`winemetal_unix.c`)**:
  - Por defecto (`MULLION_CPU_COPY_PARALLEL_MIN_BYTES=auto` o sin definir), auto-calibra el cruce de `memcpy` vs `dispatch_apply` alineado a página **midiendo en runtime** con `mach_absolute_time()` sobre tamaños derivados de `L1d`/`L2` vía `sysctlbyname` (sin constantes ni umbrales inventados). Si el modo paralelo no gana en el hardware/carga actual, permanece en `memcpy` monohilo.
  - Acepta calibración externa medida (`MULLION_CPU_COPY_PARALLEL_MIN_BYTES=<bytes>`, `MULLION_CPU_COPY_THREADS=<N>`) o desactivación explícita (`=0`).
- **`src/util/util_cpu_copy.hpp` + rutas CPU de Mullion**:
  - `Copy2D`/`Copy3D` coalescen copias contiguas (cuando `row_bytes == src_row_pitch == dst_row_pitch`) en `CreateStagingTexture`, `TDynamicLinearTexture` y lectura GDI en `d3d11_surface.hpp`.
  - `UpdateTexture` (`d3d11_context_impl.cpp`) coalesce slices 3D contiguos en una sola llamada `staging_buffer.updateContents`.
  - `CopyRGB32` (`mullion_format.cpp`) vectoriza expansión/empaquetado RGB32↔RGBA32 con NEON (`vld3q_u32`/`vst4q_u32` y `vld4q_u32`/`vst3q_u32`) en ARM64/ARM64EC con fallback escalar bit-exacto.

## Límites documentados

- **Hardware verificado en esta sesión**: únicamente **Apple M1** (4P/4E, 16 GiB RAM, 67 GB/s teóricos). La tabla de referencia M1–M4 de `arXiv:2502.05317v2` solo compara contra modelos base exactos (`Apple M1`, `Apple M2`, `Apple M3`, `Apple M4`); en Pro/Max/Ultra el campo `theoretical_gbps` queda `null` para no inventar picos.
- **M1 base vs M2–M4**: en M1 base un solo P-core ya satura ~82 % de los 67 GB/s con `memcpy` nativo de macOS, por lo que el paralelismo GCD solo aporta ganancia marginal/dependiente de carga en buffers muy grandes (>= 16–64 MiB), mientras que en M2–M4 (100–120+ GB/s) el ancho de banda monohilo queda más lejos del pico. La validación en M2/M3/M4 reales queda pendiente de correr `tools/perf/bandwidth/run.py` en esos equipos.
- **Alcance de la optimización**: solo utilidades de copia CPU en Mullion; no se realizaron builds completos de Mullion/Wine/BlackWine ni benchmarks de juegos con runtime completo. No cambia la ABI de thunks PE↔Unix.
- **No incluye `powermetrics`**: el benchmark mide ancho de banda y latencia sin requerir `sudo`.
