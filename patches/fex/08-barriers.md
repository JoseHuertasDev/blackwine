# 08-barriers — Eliminación de barreras redundantes demostrables x86→ARMv8 en FEXCore

- **Componente:** `fex` (SHA base pineado en `sources.lock`: `c2e74d8290c9ac02ad54b53dc01737779a4bcb2b`)
- **Parche:** [`08-barriers.patch`](08-barriers.patch)
- **Referencia:** S. Chakraborty, *"On Architecture to Architecture Mapping for Concurrency"* (`arXiv:2009.03846v1`, §2.1, §2.7, §4.1, §6.2, Teoremas 9–12)
- **Alcance:** Exclusivamente IR y backend ARM64 de `FEXCore`. No debilita operaciones atómicas (`CAS`/`CASPair`/`AtomicFetch*`/`AtomicSwap`) ni asume Hardware TSO.

## Cambios conectados en FEXCore

1. **Fase 1 — Pase IR `RedundantBarrierEliminationPass`** (`FEXCore/Source/Interface/IR/Passes/RedundantBarrierElimination.{h,cpp}`, registrado en `PassManager::AddDefaultPasses` bajo `!DisablePasses()`):
   - Clasifica toda operación IR mediante una lista estricta de operaciones transparentes al orden de memoria (`BarrierMemOpClass::None`: registros puros, contexto/spill privado del hilo y metadatos). Cualquier operación atómica, no temporal (`VStoreNonTemporal*`, `VLoadNonTemporal`), de mantenimiento de caché, `CycleCounter` (`RDTSC`), `Div`/`UDiv`, `FenceType::Inst` (`isb`), salto/llamada/syscall o desconocida se trata como `Opaque`.
   - Elimina `OP_FENCE` explícitos demostrablemente redundantes dentro de cada bloque básico (estado conservador en entrada/salida de bloque):
     - Duplicados y dominados hacia adelante: `Fence(LoadStore) → {LoadStore, Load, Store}`, `Fence(Load) → [GuestStore*] → Fence(Load)` (Teorema 12) y `Fence(Store) → [GuestLoad*] → Fence(Store)` (Teorema 11).
     - Absorción hacia atrás exacta ante fallos: `Fence(Load|Store) → [None*] → Fence(LoadStore)` elimina la barrera débil previa solo si ninguna operación con memoria o posible fallo media entre ambas.

2. **Fase 2 — Análisis de semibarreras vectoriales TSO en `Arm64JITCore`** (`JITClass.h`, `JIT.cpp`, `MemoryOps.cpp`):
   - Activo únicamente cuando `!O0` y `CTX->IsVectorAtomicTSOEnabled()` es verdadero (TSO vectorial por software). Si se activa Hardware TSO o `-O0`, conserva el comportamiento previo intacto.
   - Ejecuta dos recorridos intra-bloque (`AnalyzeVectorTSOBarriers`):
     - **Hacia adelante (barreras `dmb ish` previas en `StoreMemTSO(FPR)` y `VStoreVectorElement`):**
       - Omite `dmb ish` si está inmediatamente dominada por `Fence(LoadStore)` (`dmb sy`) sin accesos intermedios, por `full barrier + Fence(Store)` sin escrituras/lecturas intermedias, o por una escritura de 1 byte (`OpSize::i8Bit`) a la misma dirección SSA exacta (`po|loc`, Teorema 11).
       - Debilita `dmb ish → dmb ishst` (Teoremas 10–11) en escrituras vectoriales consecutivas sin lecturas ni operaciones `Opaque` desde una barrera completa previa del bloque.
     - **Hacia atrás (barreras `dmb ishld` posteriores en `LoadMemTSO(FPR)`, `VLoadVectorElement` y `VBroadcastFromMem`):**
       - Omite `dmb ishld` si está post-dominada dentro del bloque (solo operaciones `None` intermedias) por una `dmb ish` mantenida en un `VectorStoreTSO`, por `Fence(LoadStore)` (`dmb sy`) o por `Fence(Load)` (`dmb ld`) (ej. `Load; MFENCE; Store` reduce 3 barreras a 1, §2.7).

## Compatibilidad y límites documentados

- **Solo intra-bloque:** las entradas y salidas de bloque se tratan de forma conservadora (asumiendo lecturas/escrituras arbitrarias previas y posteriores). No se eliminan barreras a través de aristas del CFG ni entre bloques separados.
- **Sin debilitamiento de atómicas:** `CAS`, `CASPair`, `AtomicSwap` y `AtomicFetch*` se mantienen intactas y actúan como `Opaque` (no subsumen `dmb sy` para `St(X); RMW_AL(Y); Ld(Z)` bajo ARMv8).
- **Sin modificar backpatching GPR TSO:** `LoadMemTSO`/`StoreMemTSO` de `RegClass::GPR` y sus huecos `nop` de backpatching desalineado no se modifican; `stlr` tampoco subsume `dmb ishld` de una carga vectorial previa.
- **Escrituras multibyte a igual dirección:** para tamaños > 8 bits (`16`–`256` bits), la segunda escritura solo se debilita a `dmb ishst` (nunca se omite) para evitar reordenamiento entre sub-palabras/bytes en accesos desalineados o sin atomicidad de 128 bits.
- **Hardware TSO (`SupportsHardwareTSO=true`):** cuando Apple Silicon Hardware TSO está activo, `IsVectorAtomicTSOEnabled()` es `false`, por lo que la Fase 2 no emite ni modifica semibarreras (solo aplica la Fase 1 a `LFENCE`/`SFENCE`/`MFENCE` explícitos).
- **`FEX_O0=1`:** desactiva ambas fases para depuración/compatibilidad exacta.
- **Compilación y pruebas realizadas:** compilación cruzada exitosa de las 4 unidades C++ modificadas (`RedundantBarrierElimination.o`, `PassManager.o`, `MemoryOps.o`, `JIT.o`) tanto en `arm64ec-w64-mingw32` como en `aarch64-w64-mingw32`, más ejecución nativa ARM64 de `FEXCore/unittests/APITests/RedundantBarrierElimination.cpp` (68/68 checks, incluyendo `IRValidation` y 3 litmus multihilo MP/SB/LB de 100k iteraciones c/u con 0 violaciones). No se realizó build completo ni ejecución end-to-end de Wine/FEX.
