# 02-olla — Reuso de recursos temporales por vida útil demostrada en escalado MetalFX (Mullion)

Referencia: Steiner et al., *OLLA: Optimizing the Lifetime and Location of Arrays to Reduce the Memory Usage of Neural Networks* (`arXiv:2210.12924v2`, `facebookresearch/model_opt`).

- **Base Mullion (`sources.lock`)**: `ed756be446dfa93366f42e68c11aec325a70f895`
- **Parche**: `patches/mullion/02-olla.patch`

## Qué implementa

1. **Planificador OLLA (`src/mullion/mullion_olla.hpp`)**:
   - Modela un grafo acíclico dirigido (DAG) de pases y recursos temporales con tamaño, alineación, productor, consumidores, aristas de control y grupos de exclusión mutua.
   - Calcula cotas `ASAP`/`ALAP` (sección 4.1), rango de vida útil máxima `MUL(e)` (ec. 11), `PRES(e)` (ec. 12) y precedencia transitiva memoizada `IsInTransitiveFanin` / `e1 <_prec e2` (sección 4.2, función 2).
   - Demuestra disjuntividad de vida útil (`CanShareMemory`) por `MUL` estrictamente disjunto, precedencia transitiva o ramas mutuamente excluyentes.
   - Planifica offsets alineados dentro de una única reserva compartida mediante pre-colocación piramidal (algoritmo 5, `PreAllocateAddresses`), greedy multi-orden y solver exacto branch-and-bound acotado (`N <= 16`, presupuesto `8192` pasos) para eliminar fragmentación (caso figura 4 del paper).
   - Verificador independiente `VerifyPlan` (fail-closed) que comprueba alineación, límites y no-solapamiento de todo par en conflicto antes de aceptar cualquier plan.

2. **Conexión en ruta de escalado MetalFX (`src/d3d12/d3d12_command_list.cpp`, `src/d3d12/d3d12_command_encoder.hpp`)**:
   - Reemplaza las asignaciones independientes (`newTexture`) de los temporales de `UpscalerCache` (`SpatialColor` durante warming, `TemporalColor`, `DepthConvert`/`DepthStage`, `MotionConvert`/`MotionStage`, `ReactiveStage`) por `OllaTransientPool` sobre un único `WMTHeapTypePlacement` privado (`WMTResourceStorageModePrivate | WMTResourceHazardTrackingModeUntracked`) registrado en residencia del dispositivo.
   - Retiene la residencia del heap mediante `UpscaleEncoderData::transient_heap` (`std::shared_ptr<void>`) hasta que `DiscardPasses` destruye el pase tras completar el GPU.
   - Reutiliza el mismo heap y las mismas texturas en estado estacionario (cero asignaciones por frame) y reaprovecha el heap en cambios de modo (`SpatialUpscale` → `TemporalUpscale`, `DepthConvert` ↔ `DepthStage`, `MotionConvert` ↔ `MotionStage`) liberando slots inactivos.
   - Evita por completo el allocator global y los encoders de render.

3. **Pruebas focalizadas (`tests/host/olla.cpp`, `tests/host/meson.build`)**:
   - Registra `host_olla` en la suite `host`.
   - Cubre figura 4 (eliminación de fragmentación frente a greedy cronológico), precedencia en diamante (`e0 <_prec e3`), DAG completo de escalado MetalFX (`PlanUpscaleTransients`), cadenas ping-pong con alineaciones heterogéneas, validación fail-closed (ciclos, auto-bucles, alineación inválida, overflow) y fallback piramidal para grafos grandes (`N > 16`).

## Compatibilidad y kill-switch

- Activado por defecto; `MULLION_OLLA_UPSCALE=0` desactiva el placement heap y vuelve al camino standalone original (`device.newTexture`) sin cambiar APIs D3D12/FFX/NGX/MetalFX.
- Ante cualquier fallo de `heapTextureSizeAndAlign`, `VerifyPlan`, `newHeap` o `heap.newTexture`, hace fallback automático y transparente a texturas standalone.

## Límites documentados

- **Alcance acotado**: solo cubre los recursos temporales privados del pipeline de escalado/preprocesado MetalFX en D3D12 (`UpscalerCache` en `SpatialUpscale` y `TemporalUpscale`). No modifica el allocator global de recursos D3D12, `DenoisedUpscale`, `FrameInterpolate`, el presentador GDI ni el camino D3D11.
- **No reordena pases del juego**: optimiza ubicaciones y reuso por vida útil demostrada sobre el grafo fijo de preprocesado/escalado; no reordena pases arbitrarios de render/compute del comando D3D12.
- **Concurrencia dentro de un mismo frame**: los temporales leídos simultáneamente por `encodeTemporalScale` (`color`, `depth` activo, `motion` activo, `reactive`) tienen vidas solapadas y por tanto reciben offsets estrictamente disjuntos dentro del heap compartido; el ahorro por aliasing ocurre entre fases secuenciales (`SpatialUpscale` warming → `TemporalUpscale`), ramas mutuamente excluyentes (`DepthConvert` ↔ `DepthStage`, `MotionConvert` ↔ `MotionStage`) y liberación inmediata de slots inactivos, además de consolidar múltiples asignaciones en un único heap.
- **Protección de compresión depth/stencil en Apple Silicon**: cuando una textura depth/stencil con copia parcial subrect (DRS) aliasaría un rango usado previamente por otro formato/tamaño en el heap reutilizado, se fuerza un heap limpio en lugar de reusar el bloque in-place para evitar metadatos de compresión residuales.
- **Política de histéresis del heap**: el heap existente se reutiliza mientras `required <= capacity <= 2 * required`; si el tamaño requerido cae por debajo de la mitad, se reasigna un heap más pequeño (el anterior se libera al completar los command buffers en vuelo).
- **Solver exacto acotado**: el branch-and-bound exacto aplica hasta `16` recursos activos (`8192` pasos máx.); grafos mayores usan pre-colocación piramidal (algoritmo 5) + greedy multi-orden verificado por `VerifyPlan`.
- **Verificación de runtime**: validado con pruebas unitarias C++20 bajo ASan/UBSan, verificación de sintaxis/tipos ARM64EC (`arm64ec-w64-mingw32-g++`) sobre `d3d12_command_{list,allocator,queue}.cpp` y prueba nativa en GPU Apple M1 con `MTL_DEBUG_LAYER=1`; no se realizó compilación completa de Mullion ni prueba end-to-end dentro de un juego bajo Wine.
