# 01-gmlake: Pool y coalescencia de rangos libres para buffers GPU en Mullion

- **Componente:** `mullion` (base pineada en [`sources.lock`](../../sources.lock): `ed756be446dfa93366f42e68c11aec325a70f895`)
- **Parche:** [`patches/mullion/01-gmlake.patch`](01-gmlake.patch)
- **Referencia:** GMLake (ASPLOS '24, `arXiv:2401.08156`, `antgroup/glake`)

## Resumen de la implementación

- **`src/mullion/mullion_buffer_pool.hpp` (`BufferRangePool`):** asignador genérico C++20 de rangos libres sobre slabs compatibles (`domain`), con búsqueda best-fit O(log N) (con salto O(log N) para alineaciones grandes), división de bloques con umbral anti-astillas (`min_allocation_size = 256 B`), coalescencia bidireccional inmediata (izquierda/derecha) al liberar rangos, separación entre rangos vírgenes (`zeroed`) y sucios (`dirty`), retiro diferido detrás de fences monotónicos (`retire`/`reclaim`) y desalojo de slabs vacíos por edad/tope/presión de memoria.
- **`src/mullion/mullion_buffer.hpp` / `.cpp`:** sobrecarga compatible de `Buffer::place(heap, offset, options, backing_length)` que preserva el modo de caché/almacenamiento (`Private`, `Shared`, `Shared + WriteCombined`) y mantiene intacta la firma existente.
- **Conexión en D3D12 (`d3d12_device.{hpp,cpp}`, `d3d12_buffer.cpp`, `d3d12_heap.cpp`, `d3d12_command_queue.cpp`, `mullion.conf`):**
  - Los buffers committed de D3D12 elegibles se subalocan sobre slabs `MTLHeap` (`WMTHeapTypePlacement`) por dominio compatible (`Private`, `Shared`, `Shared+WriteCombined`), con un único registro en `MTLResidencySet` por slab.
  - Al destruir un `MTLD3D12Buffer`, su VA se desregistra de inmediato y su rango solo vuelve al pool **dentro de `EndAfterWorkInFlight`**, después de completar las fences/colas GPU y tras destruir el `WMT::Buffer` colocado.
  - Respeta `D3D12_HEAP_FLAG_CREATE_NOT_ZEROED`: rangos sucios solo se reutilizan sin limpieza cuando el flag está activo, o en buffers visibles por CPU tras `memset(..., 0, ...)`; los buffers `DEFAULT` sin `CREATE_NOT_ZEROED` solo toman rangos vírgenes kernel-zeroed.
  - Respeta presupuesto/presión (`AgeBufferPool()` en `ExecuteCommandLists`, heartbeat, OOM en `CreateCommitted`/`CreateHeap` y cierre del dispositivo) y contabiliza memoria libre con `PooledMemory`.
  - Configurable con `d3d12.bufferPool = True` en `mullion.conf` o `MULLION_D3D12_BUFFER_POOL=0` para desactivar y volver a buffers standalone.
  - Reporta métricas (`bufpool=...`) al final de `[MEM_STATS]` manteniendo compatibilidad con `tools/perf/analyze-session.py`.

## Exclusiones (alcance acotado)

- **No toca texturas** (`MTLD3D12Texture`, `TexturePool`, `D3D11TexturePool`).
- **No toca temporales de render** (`RingBumpState`, `DynamicBuffer`, `StagingResource`, `d3d12_command_allocator`, `d3d12_recording_arena`, descriptor/query heaps).
- **Excluye explícitamente** buffers `SHARED` / `SHARED_CROSS_ADAPTER`, `ALLOW_WRITE_WATCH`, `CREATE_NOT_RESIDENT`, buffers `Placed`, `Reserved`/sparse, importados y buffers mayores a `16 MiB` (que siguen por la ruta standalone).

## Límites conocidos

1. **Sin Virtual Memory Stitching (VMS) no contiguo en Metal:** a diferencia de CUDA (`cuMemAddressReserve`/`cuMemMap` de GMLake), Metal no permite ensamblar páginas físicas no contiguas en un `MTLBuffer` general con vistas `MTLTextureTypeTextureBuffer` y mapeo CPU. La defragmentación opera por coalescencia de rangos contiguos dentro de cada slab `MTLHeapTypePlacement` y por reuso/desalojo de slabs completos; huecos dispersos no adyacentes en distintos slabs no pueden fusionarse virtualmente.
2. **Buffers `DEFAULT` (GPU-private) sin `D3D12_HEAP_FLAG_CREATE_NOT_ZEROED`:** para preservar la garantía D3D12 de inicialización en cero sin inyectar pases blit/clear adicionales, solo reutilizan rangos vírgenes de slabs nuevos (nunca rangos sucios de buffers previos); los rangos liberados sí se coalescen y reutilizan por buffers `CREATE_NOT_ZEROED`, y los slabs sucios vacíos se desalojan antes de abrir un slab virgen nuevo para evitar crecimiento acotado.
3. **`Evict()` / `MakeResident()` granular:** como un buffer pooled reside en un slab `MTLHeap` compartido, `Evict()` sobre un buffer individual dentro del slab es no-op (igual que los placed resources sobre un heap D3D12); los recursos creados con `D3D12_HEAP_FLAG_CREATE_NOT_RESIDENT` quedan excluidos del pool para conservar evicción individual.
4. **D3D11:** el parche conecta únicamente committed buffers de D3D12 (donde existe el mayor churn de buffers de tamaños irregulares y `MTLHeapTypePlacement` + `EndAfterWorkInFlight`); D3D11 queda sin cambios.
5. **Validación en esta rama:** se ejecutaron pruebas focalizadas de host (`tests/host/buffer_pool.cpp` con ASan+UBSan), prueba nativa sobre Metal en Apple Silicon M1 con `MTLHeapTypePlacement` + blit + fence + coalescencia y chequeo de compilación cruzada (`arm64ec`, `x86_64` e `i686` con `llvm-mingw`), sin compilación completa de Mullion ni benchmark end-to-end en juego (pendiente tras integración del parche).
