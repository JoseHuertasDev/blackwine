# Plan 0005: Preparación a Producción y Release Público v1.0 (BlackWine)

- **Actualizado:** 17-dic-2026
- **Base técnica:** [Plan 0004](0004-plan-wine-arm64.md) y [ADR 0001](../adr/0001-arquitectura-wine-arm64-fex.md)
- **Estado:** Activo (Fases 1–5 implementadas; smoke DX11/DX12 con SIP activado verificado; Fase 6 de QA final en Mac limpia y release pendiente)

---

## Decisiones cerradas de producto

0. **Marca oficial `BlackWine` e interfaz bilingüe (EN/ES):** `BlackWine.app` es el nombre visible en UI, menú, ventana, accesos en `~/Applications/BlackWine/`, instalador `.dmg`, docs y README, con soporte bilingüe inglés (`en`) y español (`es`) (`AppLanguage.system` automático según macOS + cambio en vivo sin reiniciar desde Onboarding y Ajustes). Los identificadores técnicos internos se mantienen en minúsculas por convención y compatibilidad de migración (`io.blackwine.app`, `io.blackwine.loader`, `blackwinectl`, `BLACKWINE_*`, `~/.blackwine/`).
1. **Requisitos oficiales ("M1 16 GB o superior"):**
   - **Chip:** Apple Silicon M1 o superior (Intel bloqueado).
   - **SO:** macOS 27.0 o superior (bloqueante; `LSMinimumSystemVersion` fijado en `27.0`).
   - **RAM unificada:** 16 GB como mínimo oficial para juegos; en Macs de 8 GB mostrar aviso amarillo no bloqueante ("Apps de Windows y juegos livianos funcionan; juegos modernos requieren 16 GB o más").
   - **Almacenamiento:** 5 GB libres mínimos antes de instalar el motor.
2. **Producción firmada y notarizada:**
   - No se expone ninguna guía de SIP/AMFI (`csrutil`) al usuario final en builds de producción.
   - Se usa la capability pública `Cross-architecture Compatibility Framework` (`com.apple.developer.cross-architecture-support`, `isPublic: true`, `editable: true`, `distributionApprovalRequired: false` en Xcode 27.2, habilitada para `APPLE_DEVELOPER_PROGRAM` con `DEVELOPER_ID`) mediante Provisioning Profile embebido en el loader bundle `wine.app`.
3. **Telemetría técnica obligatoria al aceptar los Términos:**
   - Aceptación obligatoria en el primer arranque (`Aceptar y continuar` / `Salir`, versionada).
   - Anonimizada y redactada antes de salir de la Mac (crashes, FPS/frame-time sin HUD visual desde `mullion`, hardware bucket y SHAs del build; cero datos personales, cero rutas con usuario, cero credenciales, cero IPs almacenadas).
   - JSON estructurado consultable por agentes de QA y debugging.
   - En compilaciones desde código fuente sin `BLACKWINE_TELEMETRY_URL`, queda inactiva (cumplimiento GPL-3.0).
4. **Apoyo al proyecto (GitHub Sponsors + Cafecito) y créditos open source:**
   - GitHub Sponsors (`https://github.com/sponsors/JoseHuertasDev`, con override opcional vía `BlackWineSponsorsURL`) y Cafecito (`https://cafecito.app/jhuertasdev`) activos con enrutamiento automático por región (Cafecito en Argentina, GitHub Sponsors fuera de Argentina; ambos accesibles en Ajustes, onboarding, sidebar, nudge post-sesión y README).
   - Hoja dedicada de Créditos y licencias open source (fuente única `OpenSourceNotices` para UI + [`app/NOTICE.md`](../../app/NOTICE.md)).

---

## Fase 1: Firma Apple Developer, `wine.app` con entitlement y `LSMinimumSystemVersion = 27.0`

**Objetivo:** renombrar la marca visible a `BlackWine` y validar que `BlackWine.app` y su loader Wine ARM64 firman, notarizan y corren con `com.apple.developer.cross-architecture-support` y Hardware TSO bajo Apple Developer ID.

- [x] Crear certificado `Developer ID Application` en el llavero local (Team de Apple Developer Program). (Falta guardar credenciales de `xcrun notarytool` al notarizar el primer `.dmg`).
- [x] En `developer.apple.com` (Certificates, Identifiers & Profiles):
  - App IDs `io.blackwine.app` (`BlackWine`) y `io.blackwine.loader` (`BlackWine Loader`) registrados.
  - `Cross-architecture Compatibility Framework` habilitado en `io.blackwine.loader` (self-service, sin aprobación manual).
  - Developer ID Provisioning Profile descargado en `~/.blackwine/signing/blackwine-loader.provisionprofile` (`com.apple.developer.cross-architecture-support = true`, `ProvisionsAllDevices = true`) y verificado con `codesign --verify --deep --strict` + Hardened Runtime (`Runtime Version=12.0.0`).
- [x] Envolver el loader Wine ARM64 en `wine.app/Contents/MacOS/wine` con `CFBundleIdentifier = io.blackwine.loader` + `Contents/embedded.provisionprofile` (`chmod 644`) en [`scripts/sign-local-loader.sh`](../../scripts/sign-local-loader.sh), [`scripts/build-app.sh`](../../scripts/build-app.sh), [`scripts/package-runtime.sh`](../../scripts/package-runtime.sh) y [`scripts/release.sh`](../../scripts/release.sh) (aprovechando soporte de `loader/main.c` en `JoseHuertasDev/MetalSharp-Wine` rama `blackwine/wine`).
- [x] Renombrar la superficie visible a `BlackWine` (`BlackWine.app`, `CFBundleName`/`CFBundleDisplayName`, ventana, menú, accesos en `~/Applications/BlackWine/`, copias de UI EN/ES y docs).
- [x] Actualizar [`scripts/build-app.sh`](../../scripts/build-app.sh):
  - Subir `LSMinimumSystemVersion` a `27.0`.
  - Soportar firma real con `BLACKWINE_SIGN_IDENTITY` (`--options runtime --timestamp`) y `BLACKWINE_LOADER_PROFILE` manteniendo fallback ad-hoc solo para desarrollo local.
- [x] Retirar la tarjeta/comando `csrutil enable --without debug` de la UI de producción en [`SettingsView.swift`](../../app/Sources/BlackwineApp/Views/SettingsView.swift) y [`LibraryView.swift`](../../app/Sources/BlackwineApp/Views/LibraryView.swift).
- [x] Validado con SIP re-activado (`csrutil enable`) y `nvram boot-args` limpio en Apple M1 / macOS 27.2.1: `dx12_smoke_x64.exe` (`SMOKE PASS`) y `dx11_smoke_x86.exe` pasan bajo firma oficial `Developer ID Application` + `embedded.provisionprofile`.

**Criterio de cierre:** `codesign --verify --deep --strict` y pruebas de humo DX11/DX12 validadas con SIP activado (`csrutil enable`) y `nvram boot-args` limpio; `xcrun notarytool submit --wait` y `spctl --assess` se ejecutan al generar el primer release público en Fase 6.

---

## Fase 2: Requisitos del sistema, "Agregar juego que ya tenés" (caso *Spider-Man*) y condiciones en vivo

**Objetivo:** permitir agregar un juego ya instalado en carpeta arrastrándolo o eligiéndolo, con chequeo previo del hardware.

- [x] Implementar `SystemRequirements` en `BlackwineCore`:
  - Verifica Apple Silicon (`arm64`), macOS `>= 27.0`, RAM física (`>= 16 GB` OK / `< 16 GB` aviso amarillo) y espacio libre (`>= 5 GB`).
- [x] Conectar [`AppInstaller.scanFolder(_:)`](../../app/Sources/BlackwineCore/Installer/AppInstaller.swift) a [`AddExistingGameSheet.swift`](../../app/Sources/BlackwineApp/Views/AddExistingGameSheet.swift):
  - Habilitar selección y drag-and-drop de carpetas además de `.exe`/`.msi` en [`AppModel.swift`](../../app/Sources/BlackwineApp/AppModel.swift).
  - Preseleccionar el `.exe` principal, extraer ícono PE, sugerir nombre limpio y clasificar `Juego` vs `App` sin mostrar jerga técnica.
  - Selector secundario colapsado *"Elegir otro ejecutable…"* / *"Choose another executable…"* cuando haya múltiples candidatos.
  - Crear un prefix/entorno aislado propio para juegos ya instalados (sin mover ni modificar la carpeta original del juego).
- [x] Simplificar Empty State y menú `+` en dos caminos claros:
  1. Agregar juego o app ya instalada (carpeta o `.exe`).
  2. Instalar desde archivo (`setup.exe` / `.msi`).
- [x] Agregar `MacConditions` (aviso en [`AppDetailView.swift`](../../app/Sources/BlackwineApp/Views/AppDetailView.swift) ante Low Power Mode, batería sin cargador o throttling térmico) y modal Guía gráfica bilingüe EN/ES.

**Criterio de cierre:** `cd app && swift test` en verde (`SystemRequirements`, `MacConditions`, `AppInstaller`); drag-and-drop o selector de carpeta funcional en UI.

---

## Fase 3: Onboarding obligatorio (Términos + Telemetría), GitHub Sponsors / Cafecito y Créditos Open Source

**Objetivo:** completar la experiencia de primer arranque, los enlaces de apoyo por región y el reconocimiento a los proyectos upstream.

- [x] Implementar [`OnboardingSheet.swift`](../../app/Sources/BlackwineApp/Views/OnboardingSheet.swift) (3 pasos en primer arranque + selector EN/ES en vivo):
  1. **Términos de uso y telemetría (gate obligatorio):** explicación clara de qué datos técnicos anónimos se envían y qué nunca se recopila. Únicas acciones: `Salir` / `Quit` y `Aceptar y continuar` / `Agree & Continue` (versionado).
  2. **Chequeo de tu Mac + Motor:** muestra resultado de `SystemRequirements` y progreso de descarga/validación del motor.
  3. **Todo listo:** cómo agregar el primer juego + botón visible de apoyo según región.
- [x] Integrar GitHub Sponsors (`https://github.com/sponsors/JoseHuertasDev`, override vía `BlackWineSponsorsURL`) y Cafecito (`https://cafecito.app/jhuertasdev`) con enrutamiento automático por región (Cafecito en Argentina, GitHub Sponsors fuera de Argentina, ambos accesibles):
  - Tarjeta fija en el pie del sidebar (`Buy me a Cafecito` / `Invitame un cafecito` / `GitHub Sponsors`).
  - Nudge post-sesión al cerrar un juego/app con salida limpia (`>= 10 min`, cooldown de 3 días y cierre en 1 clic).
  - Tarjeta en Ajustes, ítem de menú macOS y sección en [`README.md`](../../README.md).
- [x] Crear [`OpenSourceNotices.swift`](../../app/Sources/BlackwineCore/Guides/OpenSourceNotices.swift) en `BlackwineCore` como fuente única para:
  - Modal "Créditos y licencias open source" en [`GuidesAndCreditsViews.swift`](../../app/Sources/BlackwineApp/Views/GuidesAndCreditsViews.swift) accesible desde Ajustes y menú Ayuda.
  - [`app/NOTICE.md`](../../app/NOTICE.md) sincronizado vía `blackwinectl write-notices app/NOTICE.md`.
  - Atribución, links y licencias de WineHQ, `metalsharp/MetalSharp-Wine`, `FEX-Emu/FEX`, `dttdrv/mullion`, `3Shain/dxmt`, `FlakeIdea/alloy`, `metalsharp/WineMetalGL`, Wine Mono, AMD FidelityFX SDK headers, dependencias runtime y forks en `JoseHuertasDev/*`.

**Criterio de cierre:** `OpenSourceNotices`, `SupportLinks` y `TermsOfUse` validados por tests unitarios; `app/NOTICE.md` y la UI comparten exactamente la misma fuente de datos.

---

## Fase 4: Telemetría anonimizada de crashes, FPS y hardware (Agent-Ready)

**Objetivo:** capturar rendimiento real sin activar el HUD visual y firmas de crash redactadas consultables por agentes.

- [x] Instrumentación liviana en `JoseHuertasDev/mullion` (commit `b82eb9836d` en [`sources.lock`](../../sources.lock)):
  - Acumulador en presentador DXGI/Metal controlado por `BLACKWINE_METRICS_OUT=<ruta.json>` (flush periódico cada 30 s + al cerrar): `frames_total`, `fps_avg`, `fps_p1` (1 % low), `frame_time_p95_ms`, `stutters_over_50ms`, `pso_compiles`, `metal_api`, `metalfx`, `framegen`, `resolution`.
- [x] Colector y redactor en `BlackwineCore` (conectado en `AppModel`):
  - [`LogRedactor.swift`](../../app/Sources/BlackwineCore/Telemetry/LogRedactor.swift): remueve `/Users/<user>`, `C:\users\<user>`, tokens/passwords/Bearer, SteamID64 e IPs externas.
  - [`CrashAnalyzer.swift`](../../app/Sources/BlackwineCore/Telemetry/CrashAnalyzer.swift): clasifica `cleanExit`, `crash`, `deviceLost`, `outOfMemory`, `missingDLL`, `antiCheat`, `hang`, `failed` y genera `signatureHash`.
  - [`SessionTelemetry.swift`](../../app/Sources/BlackwineCore/Telemetry/SessionTelemetry.swift): arma `SessionTelemetryPayload` (hardware bucket, SHAs del build, métricas de `mullion`, RAM pico del prefix vía `proc_taskinfo`, térmica/Low Power Mode) con envío en background y cola local de reintento (`TelemetryClient`).
- [x] Backend de ingesta + API para agentes en [`server/telemetry/`](../../server/telemetry/README.md):
  - Cloudflare Worker + D1 (`POST /v1/session`, `GET /health`, `GET /v1/admin/crashes`, `GET /v1/admin/perf`, `GET /v1/admin/sessions/:id`) con pruebas locales en `worker.test.mjs` (pendiente deploy productivo en Cloudflare con `wrangler` y configurar `BLACKWINE_TELEMETRY_URL`).

**Criterio de cierre:** `LogRedactor`, `CrashAnalyzer`, `SessionTelemetryPayload` y `TelemetryClient` pasan tests contra servidor loopback `127.0.0.1`.

---

## Fase 5: Empaquetado todo-en-uno (`ULMO`), descarga opcional del motor, Homebrew Cask y Auto-Update

**Objetivo:** bajar de los ~3,0 GB iniciales a un único `BlackWine-<ver>-arm64.dmg` todo-en-uno (~200–250 MB comprimido en LZMA `ULMO`) con el motor ARM64 adelgazado y firmado adentro, manteniendo la descarga separada como opción.

- [x] Script de empaquetado del runtime [`scripts/package-runtime.sh`](../../scripts/package-runtime.sh):
  - Elimina `include/`, `.a`/`.la` estáticas y herramientas de compilación, y stripea símbolos debug no esenciales.
  - Incluye carpeta `licenses/` con textos completos y `SOURCES.md` con commits pineados de [`sources.lock`](../../sources.lock).
  - Verifica 0 referencias a `/opt/homebrew` y `/Users/` mediante `otool -L`.
  - Firma `wine.app` (`embedded.provisionprofile` con permisos `0644`), `wineserver`, `*.so` y `*.dylib` con `Developer ID Application` (o ad-hoc en desarrollo).
  - Comprime a `blackwine-runtime-<ver>-arm64.tar.xz` y genera `components.json` con SHA-256 y SHAs de [`sources.lock`](../../sources.lock).
- [x] Descarga y actualización del motor en `BlackwineCore` + UI ([`RuntimeDownloader.swift`](../../app/Sources/BlackwineCore/Updates/RuntimeDownloader.swift)):
  - Descarga con progreso, verificación SHA-256 e instalación atómica en `~/Library/Application Support/blackwine/runtime/`.
- [x] Script de release [`scripts/release.sh`](../../scripts/release.sh), auto-updater [`AppUpdater.swift`](../../app/Sources/BlackwineCore/Updates/AppUpdater.swift) y Cask de Homebrew [`packaging/homebrew/blackwine.rb`](../../packaging/homebrew/blackwine.rb):
  - Empaqueta por defecto `BlackWine-<ver>-arm64.dmg` todo-en-uno en formato `ULMO` (LZMA) + `.zip` + `latest.json` + `SHA256SUMS.txt` con soporte de notarización (`BLACKWINE_NOTARY_PROFILE`) y modo dividido opcional (`--no-embed-runtime`).

**Criterio de cierre:** `RuntimeDownloader` y `AppUpdater` pasan tests unitarios completos (manifest, SHA-256, instalación atómica, validación de bundle ID/semver).

---

## Fase 6: QA end-to-end con SIP activado y Release Público v1.0

**Objetivo:** validar el instalador, la telemetría y los juegos reales antes de publicar.

- [x] Verificación base con SIP re-activado (`csrutil enable`) y `nvram boot-args` limpio en Apple M1 / macOS 27.2.1: `dx12_smoke_x64.exe` (`SMOKE PASS`) y `dx11_smoke_x86.exe` pasan bajo firma oficial `Developer ID Application` + `embedded.provisionprofile`.
- [ ] Desplegar [`server/telemetry/`](../../server/telemetry/README.md) en Cloudflare Workers + D1 y definir URLs productivas (`BLACKWINE_TELEMETRY_URL`, `BLACKWINE_COMPONENTS_URL`, `BLACKWINE_UPDATE_FEED_URL`).
- [ ] Probar en una Mac o volumen limpio de macOS 27 con SIP activado, sin `amfi_get_out_of_my_way` y sin Homebrew instalado:
  1. Abrir `BlackWine-1.0.0-arm64.dmg` → arrastrar a `/Applications` → abrir sin alertas de Gatekeeper.
  2. Completar Onboarding (Términos → Chequeo Mac → Descarga de motor ~190–200 MB) en inglés y español.
  3. Probar: 2 apps Win32 (`7-Zip`, `Notepad++`), 1 launcher (`EA App` o `Steam`) y 2–3 juegos DX11/DX12 reales (*Spider-Man*, *GravityMark*).
  4. Confirmar recepción de telemetría (FPS + hardware + crash de prueba) y enlaces de GitHub Sponsors / Cafecito / Créditos.
- [ ] Publicar en GitHub Releases (`BlackWine-1.0.0-arm64.dmg` todo-en-uno, `BlackWine-1.0.0-arm64.zip`, `latest.json`, `SHA256SUMS.txt`) y actualizar `sha256` en [`packaging/homebrew/blackwine.rb`](../../packaging/homebrew/blackwine.rb).
- [ ] (Post-v1.0 vía actualización automática del motor) Integrar `WineMetalGL` (OpenGL 1.0–4.6 y D3D1–9 → Metal) en v1.1.
