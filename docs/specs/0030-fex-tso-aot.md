# Spec 0030 — FEX Apple Silicon Hardware TSO y Cache AOT Persistente

- **Estado:** **Implementada y verificada** (Hitos 1 y 3 de [`docs/plan/0004-plan-wine-arm64.md`](../plan/0004-plan-wine-arm64.md))
- **Fork pineado:** `JoseHuertasDev/MetalSharp-Wine` rama `blackwine/fex` (ver [`sources.lock`](../../sources.lock)), compilado con `scripts/build-fex.sh` y pre-sembrado con `scripts/fex-preseed-pdata.py`

---

## 1. Apple Silicon Hardware TSO (`thread_set_x86_64_compat`)

### 1.1 Cadena actual y decisión Software TSO vs Hardware TSO
1. **UnixLib (lado macOS):** `Source/Windows/UnixLib/FEXUnixLib.cpp:77-89` implementa `FEXUnixLib_SetHardwareTSOControlHandler` vía Linux `prctl(PR_GET_MEM_MODEL / PR_SET_MEM_MODEL)`. Bajo `#ifdef __APPLE__` (líneas 8–13), `prctl` devuelve siempre `-1` → `STATUS_NOT_SUPPORTED`.
2. **Puente Windows:** `Source/Windows/Common/FEXUnixLib.cpp:123-133` expone `UnixLib::TryEnableHardwareTSO()` (llama a `FEXUnixLibFunctions::SetHardwareTSOControl` con `Enable = true`).
3. **Sondeo inicial en `ProcessInit` (antes de `CreateNewContext`):**
   - **ARM64EC:** `Source/Windows/ARM64EC/Module.cpp:1050-1054` (`ProcessInit`).
   - **WoW64:** `Source/Windows/WOW64/Module.cpp:626-630` (`BTCpuProcessInit`).
   - Respaldo redundante tras `InitCore()`: `Source/Windows/Common/TSOHandlerConfig.h:20-22`.
4. **Hallazgo crítico (`TSOEnabled` por defecto en `false`):** en este fork (`FEXCore/Source/Interface/Config/Config.json.in:603-606`, `ConfigValues.inl:86`), `TSOEnabled` es `false` por defecto. Sin `FEX_TSOENABLED=1` (o cambiar el default a `true`), **nunca se llama a `TryEnableHardwareTSO()`** y el código multihilo corre sin TSO ni de hardware ni de software.
5. **Efecto en codegen (`FEXCore`):**
   - `FEXCore/Source/Interface/Core/Core.cpp:111-112` copia `SupportsHardwareTSO = HostFeatures.SupportsHardwareTSO` y llama `UpdateAtomicTSOEmulationConfig()`.
   - `FEXCore/Source/Interface/Context/Context.h:503-514`: si `SupportsHardwareTSO == true`, apaga `AtomicTSOEmulationEnabled`, `VectorAtomicTSOEmulationEnabled` y `MemcpyAtomicTSOEmulationEnabled`.
   - `FEXCore/Source/Interface/Core/OpcodeDispatcher.h:2662-2676`: `IsTSOEnabled()` devuelve `false` primero cuando `CTX->IsHardwareTSOSupported()`, eliminando barreras `ldar`/`stlr` en `_LoadMemAutoTSO`/`_StoreMemAutoTSO`. Además omite `ForceTSO` por metadata volátil (`ImageTracker.cpp:199`, `Core.cpp:664,672,846,887`) y hacks de Mono (`Frontend.cpp:1111`).
   - Si el binario no tiene el entitlement (`com.apple.developer.cross-architecture-support`, firmado por `scripts/sign-local-loader.sh:13`), `thread_set_x86_64_compat(1)` devuelve `KERN_FAILURE (5)`, `TryEnableHardwareTSO()` retorna `false` y FEX degrada limpiamente a TSO por software (si `FEX_TSOENABLED=1`).

### 1.2 Ciclo de vida por hilo (no se hereda en macOS)
`thread_set_x86_64_compat(1)` aplica solo al pthread invocante; todo hilo nuevo nace con TSO desactivado. FEX ya resuelve el mismo patrón para `APFLG` (`EnableAPFLGForCurrentThread`, `CPUFeatures.cpp:327-331`):

- **ARM64EC:** Wine invoca `pProcessInit()` en el hilo principal (`wine/dlls/ntdll/signal_arm64ec.c:259`), luego `pThreadInit()` en el hilo principal (`:266`) y `arm64ec_thread_init() → pThreadInit()` en **cada** hilo Windows nuevo (`:283`) antes de ejecutar código invitado. **Punto exacto:** `ThreadInit()` en `Source/Windows/ARM64EC/Module.cpp:1469-1473`.
- **WoW64:** Wine invoca `pBTCpuProcessInit()` (`wine/dlls/wow64/syscall.c:1059`) y `thread_init() → pBTCpuThreadInit()` en el hilo principal y en **cada** hilo 32-bit nuevo (`:1093`) antes de `BTCpuSimulate`. **Punto exacto:** `BTCpuThreadInit()` en `Source/Windows/WOW64/Module.cpp:683-687`.
- **No tocar `DllMain` ni `WinThreadImpl`:** `CRT/CRT.cpp:26` deshabilita `DLL_THREAD_ATTACH` (`LdrDisableThreadCalloutsForDll`), y los hilos internos de FEX (`Common/Threads.cpp:21`, ej. `FEX:DiskCache`) no ejecutan código x86 y no deben activar TSO.
- **Fail-fast obligatorio:** si el proceso negoció `CTX->IsHardwareTSOSupported() == true` (omitiendo barreras SW en el JIT) y un hilo nuevo falla al activar HW TSO, debe abortar (`ERROR_AND_DIE_FMT`) para evitar corrupción silenciosa de memoria.

### 1.3 Parche mínimo propuesto (3 archivos + env/config)
1. **`Source/Windows/UnixLib/FEXUnixLib.cpp:77-89`** (usando `dlsym` para compatibilidad con `-mmacosx-version-min=15.0` en `scripts/build-fex.sh:44`):
```cpp
static NTSTATUS FEXUnixLib_SetHardwareTSOControlHandler(void* _Args) {
  auto Args = reinterpret_cast<const FEXUnixLib_SetHardwareTSOControlArgs*>(_Args);
#if defined(__APPLE__) && defined(__aarch64__)
  using SetCompatFn = int (*)(uint32_t);
  static auto SetCompat = reinterpret_cast<SetCompatFn>(dlsym(RTLD_DEFAULT, "thread_set_x86_64_compat"));
  if (!SetCompat) return STATUS_NOT_SUPPORTED;
  return SetCompat(Args->Enable ? 1U : 0U) == 0 ? STATUS_SUCCESS : STATUS_NOT_SUPPORTED;
#else
  /* código prctl Linux existente */
#endif
}
```
2. **`Source/Windows/ARM64EC/Module.cpp:1472`** (`ThreadInit`) y **`Source/Windows/WOW64/Module.cpp:686`** (`BTCpuThreadInit`):
```cpp
  if (CTX && CTX->IsHardwareTSOSupported() && !FEX::Windows::UnixLib::TryEnableHardwareTSO()) {
    ERROR_AND_DIE_FMT("FEX: Failed to enable hardware TSO on guest thread");
  }
```
3. **Configuración:** fijar `FEX_TSOENABLED=1` en el lanzador de blackwine (o cambiar `Default` a `"true"` en `Config.json.in:605`). Verificar además que `ThreadInit` idempotente en hilo principal retorna `KERN_SUCCESS` (confirmado por Mach trap `thread_set_x86_64_compat(1)`).

### 1.4 Optimización `03-tso` (selección por proceso, estado TLS por pthread y fallback seguro)
Parche acotado a `Source/Windows/` en [`patches/fex/03-tso.patch`](../../patches/fex/03-tso.patch) (contra FEX `c2e74d8290c9ac02ad54b53dc01737779a4bcb2b` en [`sources.lock`](../../sources.lock)), sin cambios en el backend `FEXCore`:

- **Fuentes primarias verificadas** *(nota: el paper arXiv:2401 corresponde a GMLake para fragmentación de memoria GPU en entrenamiento DNN, no a Hardware TSO)*:
  - **Apple Silicon Hardware TSO (`ACTLR_EL1` / `EnTSO`) y `PR_SET_MEM_MODEL`:** serie de parches LKML/Asahi Linux de Hector Martin (`prctl(PR_SET_MEM_MODEL, PR_SET_MEM_MODEL_TSO)`).
  - **FEX-Emu ARM64EC/WoW64 Hardware TSO:** integración upstream en `Source/Windows/{UnixLib,Common,ARM64EC,WOW64}` (`SetHardwareTSOControl`, `TSOHandlerConfig`, `SupportsHardwareTSO`).
  - **Interfaz macOS:** Mach trap `thread_set_x86_64_compat(uint32_t)` en `libSystem` (resuelto vía `dlsym`), bajo `com.apple.developer.cross-architecture-support`; verificado empíricamente en Apple M1 / macOS 27.2.1 (`Darwin 27.2.0`, `RELEASE_ARM64_T8103`), donde `thread_get_x86_64_compat` no existe y un proceso sin entitlement recibe `KERN_FAILURE (5)` tanto en `1` como en `0`.
- **Mejoras implementadas:**
  - **UnixLib (`Source/Windows/UnixLib/FEXUnixLib.cpp`):** inicialización única con `pthread_once` para `FEX_DISABLE_HW_TSO` (`1`/`true`/`yes`/`on`, sin `getenv` repetido ni deriva mid-process) y resolución de `thread_set_x86_64_compat`; estado por pthread en `thread_local` (ligado al ciclo de vida real del pthread en Darwin, evitando Mach traps redundantes en re-invocaciones del mismo hilo); caché atómica de 3 estados (`Unknown`/`Supported`/`Unsupported`) que evita traps redundantes cuando el proceso no tiene soporte sin silenciar fallos posteriores en hilos nuevos si el proceso ya negoció `Supported`; guardia `nullptr` y desactivación idempotente sin fallo en procesos sin entitlement.
  - **Puente Windows (`Source/Windows/Common/{FEXUnixLib.h,FEXUnixLib.cpp,TSOHandlerConfig.h}` y `ARM64EC`/`WOW64` `Module.cpp`):** centraliza `ConfigureProcessHardwareTSO` y `EnableHardwareTSOForCurrentThread` en `TSOHandlerConfig`, añade `UnixLib::DisableHardwareTSO()`, elimina la segunda sonda redundante en `TSOHandlerConfig::TSOHandlerConfig` tras un fallback a Software TSO (evitando también re-inicializaciones tardías de `DiskCache`), y mantiene activación explícita por hilo (sin omitir por TID numérico ante reciclado de IDs en Windows) con `ERROR_AND_DIE_FMT` fail-fast si un hilo invitado falla cuando el JIT ya omitió barreras SW.
- **Límites documentados:**
  - macOS no expone `thread_get_x86_64_compat`; el estado por pthread asume que ningún código ajeno invoca `thread_set_x86_64_compat(0)` sobre hilos invitados de Wine/FEX.
  - Sin el entitlement `com.apple.developer.cross-architecture-support` (o con `FEX_DISABLE_HW_TSO=1`), FEX degrada automáticamente a Software TSO (`TSOEnabled=1`) con menor rendimiento multihilo.
  - Si un hilo invitado falla al activar HW TSO después de negociar `SupportsHardwareTSO=true` en `ProcessInit`, el proceso aborta intencionalmente para impedir corrupción silenciosa de memoria; no es seguro degradar en caliente código ya compilado sin barreras.
  - Las pruebas unitarias locales no sustituyen una medición end-to-end con `wine.app` firmado con el entitlement ni compilación completa de DLLs PE.

---

## 2. FEX AOT / CodeCache Persistente en Disco

### 2.1 Compilación de `FEXOfflineCompiler{64,32}.exe` con `llvm-mingw` en macOS
- **Ya está habilitado en CMake:** `Source/Windows/CMakeLists.txt:34` incluye `Source/Tools/FEXOfflineCompiler`, que genera `FEXOfflineCompiler64.exe` bajo `arm64ec-w64-mingw32` y `FEXOfflineCompiler32.exe` bajo `aarch64-w64-mingw32` (`FEXOfflineCompiler/CMakeLists.txt:11-17`).
- `scripts/build-fex.sh` compila e instala `FEXOfflineCompiler{64,32}.exe` juntos en `$BW_RUNTIME/lib/wine/aarch64-windows/` (porque `ProcessAll()` en `FEXOfflineCompiler/Main.cpp:804-808` busca al hermano `FEXOfflineCompiler{32,64}.exe` junto a `GetModuleFileNameA` y lo lanza con `_spawnv`).
- Ejecución: `wine FEXOfflineCompiler64.exe process-all` (agrega `codemap/new/*.bin` → `codemap/ready/` y compila a `cache/`).

### 2.2 Variables de entorno y configuración (AOT CodeCache vs `DiskCache` online)
| Variable / Clave JSON | Efecto y punto exacto en código |
|---|---|
| `FEX_ENABLECODECACHINGWIP=1` | Activa grabación de CodeMaps (`ImageTracker.cpp:154-174`, `Core.cpp:1288-1290`), carga AOT en `ImageTracker::LoadAOTImages()` (`ImageTracker.cpp:175-182, 236-282`) y `StartMaximalCodeBuffer()` (`Core.cpp:383-386`). |
| `FEX_APP_CACHE_LOCATION` | Sobrescribe `%LOCALAPPDATA%\fex-emu\` (`Source/Common/Config.cpp:711-731`). **Debe ser ruta Windows con `\` final** (ej. `Z:\Users\...\cache\fex-emu\`), ya que `ImageTracker.cpp:158,246` concatena sin normalizar. |
| `FEX_ENABLECODECACHEVALIDATION=1` | Solo depuración: recompila y compara byte a byte cada bloque (`CodeCache.cpp:407-534, 918-926`). |
| `FEX_DISKCACHE=1` *(ya integrado)* | Cache online por bloque en formato Fossilize (`FEXCore/Source/Interface/Core/DiskCache.cpp:424-507`), ya conectado a `UnixLib::MapFile` (`ARM64EC/Module.cpp:1042`, `WOW64/Module.cpp:618`) con hash completo de `HostFeatures` + config + `SupportsHardwareTSO` y escritor en hilo background. Complementa a AOT (sirve también para código anónimo/JIT). |

### 2.3 Trabas reales y `TODO`s encontrados en macOS / Wine
1. **`CodeCacheConfigId = 0` hardcodeado** (`ImageTracker.cpp:245`, `FEXOfflineCompiler/Main.cpp:637,814`): solo se valida `GIT_HASH` y `FormatVersion == 3` (`CodeCache.cpp:708-717`). Cambiar `TSOEnabled`, `HardwareTSO`, `AVX` o `MaxInst` cargaría un cache incompatible. **Fix:** calcular el ID de 64 bits con el mismo hash que `DiskCache::Init` (`DiskCache.cpp:432-453`: `XXH3_64bits(HostFeatures.HashForCaching() + Config::SerializeForCache() + Is64BitMode)`).
2. **`FEXOfflineCompiler` desincronizado con runtime (TSO y env vars):**
   - `FEXOfflineCompiler/Main.cpp:437-443`: no inicializa `UnixLib::Init(NtDll)` ni llama `TryEnableHardwareTSO()` (ni consulta `metalsharp_get_version`), por lo que compila siempre con `SupportsHardwareTSO = false`. Con `TSOEnabled=1`, hornea barreras SW en el cache AOT.
   - `FEXOfflineCompiler/Main.cpp:632-634, 882-883`: pasa `char* envp[] = {nullptr}` y `ProgramName = ""` a `FEX::Config::LoadConfig`, ignorando variables `FEX_*` y overrides por app. **Fix:** pasar `_environ`, nombre de ejecutable y llamar `UnixLib::Init` + `TryEnableHardwareTSO()` (o flag `--hardware-tso`).
3. **`ProcessTerm` / `BTCpuProcessTerm` vacíos → pérdida de CodeMaps cortos:**
   - `ARM64EC/Module.cpp:1097` y `WOW64/Module.cpp:681` son `{}`. `CodeMapWriter` usa un buffer circular de 4 KiB (`CodeCache.cpp:154`) y solo vacía en overflow o en `~CodeMapWriter()` (`:161-166`). Wine invoca `pProcessTerm`/`pBTCpuProcessTerm` al terminar (`signal_arm64ec.c:1031`, `wow64/process.c:1151`), pero no corre destructores estáticos de la DLL → apps con <~340 bloques dejan `.bin` de 0 bytes que `ImportPendingCodeMaps` borra (`Main.cpp:705-709`). **Fix:** `if (!After && CTX) CTX->SetCodeMapWriter(nullptr);` en ambos `ProcessTerm`.
4. **Mapeo ejecutable vs copia y `MAP_JIT`:**
   - `ImageTracker.cpp:257-267` crea la sección del archivo de cache con `PAGE_EXECUTE_READ` y `NtMapViewOfSection(..., MEM_RESERVE | MEM_TOP_DOWN, PAGE_EXECUTE_READ)` aunque **nunca se ejecuta en sitio**: `CodeCache.cpp:785` reserva otro buffer RWX (`VirtualAllocAligned(..., Execute=true)` con `MEM_EXTENDED_PARAMETER_EC_CODE` en `AllocatorHooks.h:85-95`, respaldado por `MAP_JIT` en macOS) y `CodeCache.cpp:912,1060-1067` copia y reloca **todas** las páginas eagerly dentro de `ScopedJITWrite` (`pthread_jit_write_protect_np`).
   - **Fix en `ImageTracker.cpp:257,267`:** mapear el archivo de cache como solo lectura (`SECTION_MAP_READ` / `PAGE_READONLY`, sin `MEM_RESERVE`) para evitar conflictos con `PROT_EXEC` sobre archivos no firmados en macOS, y agregar `Allocator::FlushCodeWrites(CodeRange.data(), Size)` tras `ClearICache` (`CodeCache.cpp:1070`) para cubrir `METALSHARP_NO_MAPJIT=1`. También liberar `AOTImages[ID]` + `NtUnmapViewOfSection` en `HandleImageUnmap`.
   - `EnableLazyCodeCachingWIP` está desactivado en Windows (`CodeCache.cpp:778,911,1058`; macOS tampoco tiene `mremap`); el copy+relocate eager actual es seguro y rápido para Hito 3 inicial.
5. **Rutas NT (`\??\`):** `ImageTracker.cpp:246` usa `NtOpenFile` con `\??\<CacheDir>cache\...`, que exige ruta DOS con `\` (no rutas Unix `/Users/...`). `FEXOfflineCompiler` usa `/` con `std::filesystem`, que Wine acepta en rutas DOS (`C:\...` o `Z:\...`).

### 2.4 Pre-sembrado estático de CodeMaps desde `.pdata` de PE x64 al instalar
**Veredicto: ALTAMENTE VIABLE y de bajo costo.**

- **Formato trivial (`FEXCore/include/FEXCore/Core/CodeCache.h:85-114`, `CodeCache.cpp:102-151`):**
  1. `FileId = XXH3_64bits(tolower(basename)) ^ ((uint64_t(SizeOfImage) << 32) | TimeDateStamp)` (`ImageTracker.cpp:38-41`), calculable 100 % desde headers PE en macOS sin ejecutar Wine.
  2. Secuencia empaquetada little-endian: `SetExecutableFileId` (`{0xffffffffffffffff, 0xffffffef}, FileId` para `.exe`), `LoadExternalLibrary` (`{0xffffffffffffffff, 0xffffffff}, FileId, lowercase_win_path\0 + pad4`), seguido de registros `CodeMap::Entry { FileId, uint32_t RVA }` (12 bytes c/u).
- **Por qué `.pdata` (`IMAGE_DIRECTORY_ENTRY_EXCEPTION`) funciona tan bien en x64:** el ABI Win64 exige una entrada `RUNTIME_FUNCTION { BeginAddress, EndAddress, UnwindInfoAddress }` por cada función no-hoja. Sembrar `BeginAddress` (más `AddressOfEntryPoint` y Export Table para cubrir hojas exportadas), filtrado a secciones con `IMAGE_SCN_MEM_EXECUTE`, evita falsos positivos y aprovecha el modo **Multiblock** (`MaxInst=5000`) de FEX para compilar la mayoría de bloques básicos de cada función en la primera corrida.
- **Límites reales y mitigación:**
  - **Solo PE64 (x64):** PE32/WoW64 no tiene `.pdata` (solo entrypoint + exports; el resto viene del perfil runtime).
  - **Hojas no exportadas, jump tables y binarios empacados/JIT (.NET/V8/UPX):** los bloques no cubiertos hacen JIT normal y se capturan en `codemap/new/` para fusionarse en la siguiente corrida; `CheckIfBlockIsCacheable` (`Main.cpp:542`) descarta relocaciones inválidas, y filtrar RVAs a secciones ejecutables evita el assert de límites (`Main.cpp:531-536`).
  - **Presupuesto de tiempo/disco:** en juegos grandes (>100k funciones), limitar el pre-sembrado post-instalación al `.exe` principal y `.dll` propias (>1 MiB, excluyendo DLLs builtin de Wine) y correr `wine FEXOfflineCompiler64.exe process-all` en segundo plano con prioridad baja.

---

## 3. Estado de implementación (verificado en Apple M1, macOS 27.2.1)
1. **Hardware TSO (`fex/macos-hw-tso`):** implementado en `FEXUnixLib.cpp`, `ARM64EC/Module.cpp` y `WOW64/Module.cpp` con fail-fast por hilo y `FEX_TSOENABLED=1` en el lanzador.
2. **AOT `CodeCache` (`fex/aot-codecache-config-id`):** aplicados los 4 fixes (`ComputeConfigId` XXH3, `_environ` + HW TSO + `JITWriteProtect` en `FEXOfflineCompiler`, flush en `ProcessTerm`/`BTCpuProcessTerm`, y `PAGE_READONLY` en `LoadAOTImages`).
3. **Pre-sembrado `.pdata` y servicio en segundo plano:** implementado en `scripts/fex-preseed-pdata.py` y orquestado automáticamente por `FEXAOTService` en `app/`.
4. **Resultados medidos (`7z.exe` x64, `b 1 -md21`):** `-mmt4` `5.658 MIPS` (SW TSO) → **`15.661 MIPS` (HW TSO + AOT, 2,77×)**; arranque en frío `965,4 ms` → **`340,1 ms` (2,84× más rápido)**.
