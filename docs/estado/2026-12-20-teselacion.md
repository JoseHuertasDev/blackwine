# Teselación y presentación en Metal

[Mullion](https://github.com/JoseHuertasDev/mullion/compare/d1d022b5c44c3735cf10bd1d8102c9fe8b1f03a3...c97064c5ad6c18414ff5ebb4b93739f58f359307) limita a 16 partes por encoder los dibujos grandes de teselación que ya subdivide por instancias y pueden separarse sin romper dependencias. El compilador agrupa parches triangulares consecutivos de la misma plantilla conservando geometría, orden e identificadores. La versión de la caché pasa de 192 a 193. La primera carga puede tardar más.

En M1, M2 y M3, BlackWine activa la presentación espaciada para juegos con un runtime que admite D3D12. El reloj se aplica a presentaciones inmediatas y se omite al solicitar generación de cuadros. Cada capa calcula una hora de presentación al enviar el cuadro. La reserva desde ese instante se limita a un intervalo medio de cuadro y a 22 ms. El trabajo de la GPU consume esa reserva. Si el cuadro llega tarde, Metal puede presentarlo en cuanto esté listo. La demora total hasta la pantalla puede ser mayor. Para priorizar la respuesta de los controles, definir `MULLION_FRAME_PACING=0` en el entorno del juego y volver a abrirlo.

## Mediciones iniciales de beta.7 en M1

El ensayo de triángulos pasó de 42,74 a 29,16 ms de mediana por tanda en 24 muestras por versión, con los mismos píxeles de referencia. La mejora corresponde a esa carga de geometría.

Al girar la cámara en la misma calle, con el cambio de estabilidad se midieron 50 intervalos de más de 50 ms entre 2.586. Con los tres cambios hubo 7 entre 3.364 en las primeras dos pasadas, incluida una pausa de 633 ms cuya causa quedó abierta. En dos repeticiones con la caché caliente hubo 0 entre 2.617. La demora media desde el envío a Metal hasta la pantalla fue de 18,9 ms con el cambio de estabilidad y 41,4 ms en las repeticiones. La medición excluye el tiempo anterior al envío, incluido el del control.

En movimiento por la ciudad hubo 4 intervalos de más de 50 ms entre 1.063. La duración de las pasadas, la carga de compilación y el tráfico variaron. Quedan pendientes las sesiones largas y la validación en M2 y M3.

## Prueba local de beta.7.local.2 en M1

La revisión anterior retenía el drawable terminado hasta que venciera un temporizador en una cola de CPU. Ahora se programa la presentación en el propio command buffer de Metal. Se conserva el cálculo adaptativo por capa y se reinicia al pasar a una duración mínima explícita. Se mantienen los cambios de teselación y la versión de caché 193.

Probamos los dos juegos a 1440 × 900 en D3D12 y Metal 3 sin generación de cuadros. Se usaron copias de las partidas y entradas de teclado y ratón mediante SendInput. La instrumentación temporal de las dos versiones registró las presentaciones efectivas con `MTLDrawable.presentedTime`. El tiempo hasta pantalla empieza al solicitar la presentación a Metal. La lectura del control ocurre antes.

### Dragon Ball Sparking! ZERO

Entrenamiento de Gohan contra Vegeta en el Torneo de las Artes Marciales, sin MetalFX. Primeros 35 segundos de cada secuencia de ataques y desplazamientos.

| Versión | Pasada | FPS | p95 | Intervalos > 50 ms | Máximo | Media hasta pantalla |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| beta.7.local.1 | 1 | 27,54 | 41,97 ms | 13 | 191,25 ms | 59,6 ms |
| beta.7.local.2 | 1 | 31,36 | 33,33 ms | 0 | 50,00 ms | 41,8 ms |
| beta.7.local.1 | 2 | 29,70 | 39,41 ms | 1 | 64,39 ms | 57,2 ms |
| beta.7.local.2 | 2 | 35,37 | 33,33 ms | 1 | 116,66 ms | 37,7 ms |
| beta.7.local.2 | 3 | 32,70 | 33,33 ms | 2 | 116,66 ms | 39,5 ms |

La primera pasada incluyó comprobaciones visuales. Hubo unos segundos de superposición de entradas al inicio de la segunda pasada de local.2. La tercera se hizo por separado. El estado del combate y las compilaciones de pipelines variaron entre pasadas.

### Spider-Man Remastered

Con MetalFX, en 30 segundos de giros de cámara en la calle, local.2 registró 1.059 intervalos entre presentaciones y uno de más de 50 ms. En beta.5, los contadores agregados del juego dieron 1.066 envíos y dos intervalos de más de 50 ms. Los contadores de ambas pruebas miden etapas distintas.

En una pasada con capturas, el marcador de Shocker indicó 41 m antes de la explosión y 42 y 44 m durante el ataque. El juego siguió presentando cuadros. En esa pasada hubo 10 intervalos de más de 50 ms en diez segundos, con un máximo de 83,33 ms.

Repetimos la persecución dos veces por versión sin capturas durante las muestras. En cada reintento usamos los diez segundos que comienzan 11 segundos después del marcador de guardado `control 36`. El recorrido puede variar con el tiempo de respuesta de cada ejecución.

| Versión | Pasada | FPS | Intervalos > 50 ms | Máximo | Media hasta pantalla |
| --- | --- | ---: | ---: | ---: | ---: |
| beta.7.local.1 | 1 | 27,18 | 11 | 66,67 ms | 50,4 ms |
| beta.7.local.2 | 1 | 27,29 | 12 | 133,33 ms | 30,4 ms |
| beta.7.local.1 | 2 | 26,44 | 7 | 67,84 ms | 50,3 ms |
| beta.7.local.2 | 2 | 27,14 | 9 | 100,00 ms | 31,3 ms |

La demora media cayó unos 20 ms en esta escena y el p95 quedó en 50 ms en las cuatro muestras. Los intervalos más largos empeoraron. El de 133 ms incluyó 129 ms entre solicitudes de presentación. La cinemática previa también presentó saltos de más de 100 ms. Falta aislar la causa de esas demoras.

En otra ejecución se midieron dos pausas de 20 y 2 segundos. Los eventos de macOS de pérdida y recuperación de foco coinciden con ambas pausas. El congelamiento en primer plano sigue sin reproducirse. Con Metal Capture activo hubo un fallo de Wine al cerrar el juego, fuera de las muestras. Las mediciones corresponden a un M1 y sesiones cortas.

En el runtime final, sin el registro temporal de presentaciones, se repitió la aproximación a 41 m durante la explosión de Shocker. El juego siguió en marcha después del ataque. Las pruebas cubren ese punto de la misión, sin completarla.

En beta.7.local.1, durante 35 segundos de balanceo desde una cornisa, se midieron 29,29 FPS y 33 intervalos de más de 50 ms entre 1.025. La medición equivalente de local.2 quedó interrumpida al perder el foco. No permite comparar el balanceo entre ambas versiones.

## Variante experimental beta.7.local.3

Mullion calcula el plazo al enviar el cuadro. Cuando Metal termina, la cola de esa capa espera únicamente el tiempo que falta. Si el plazo ya pasó, solicita la presentación de inmediato. Un número de secuencia y una generación evitan entregar cuadros atrasados después de uno más nuevo o de un cambio a una duración mínima. Se conserva el límite de 22 ms desde el envío.

Se reutilizaron las mismas entradas una sola vez por juego con medición temporal de la solicitud, disponibilidad de la superficie y presentación. Los números proceden de la librería instrumentada. La aplicación local lleva la compilación limpia.

En los diez segundos de Shocker se midieron 26,66 FPS, 29,6 ms de demora media hasta la pantalla y 16 intervalos de más de 50 ms entre 266. El p95 fue de 51,95 ms y el máximo de 68,44 ms. La mayor espera observada en `nextDrawable` fue de 7 ms. En los cuatro intervalos más largos, ninguna adquisición superó el umbral de registro de 2 ms. La frecuencia de los tirones empeoró respecto de local.1 y local.2, aunque cayó el máximo frente a local.2.

En los 35 segundos de combate de Sparking! ZERO se midieron 31,45 FPS, 33,8 ms de demora media hasta la pantalla y cinco intervalos de más de 50 ms entre 1.100. El p95 fue de 36,11 ms y el máximo de 86,24 ms. Esta variante mantiene la mejora de la media sobre local.1 en el combate medido, con mayor variabilidad que local.2. Una pasada por versión no basta para atribuir los cambios a una sola causa.

## Prueba de un solo cuadro pendiente por capa

En beta.7.local.4, al terminar un cuadro se entrega primero el que quedaba pendiente. La capa conserva como máximo una referencia a un cuadro terminado en espera. Los temporizadores guardan el número de cuadro, por lo que un cambio de modo puede liberar la superficie sin esperar al temporizador. Si ya venció el plazo o faltan hasta 0,5 ms se presenta directamente. Si no hay reserva, cuadros pendientes ni callbacks anteriores se usa la presentación inmediata del command buffer. Las pruebas de host incluyen orden de finalización, reinicio y finalización fallida.

Se hizo una sola pasada con la misma secuencia de controles por juego y la instrumentación temporal. En Shocker, durante diez segundos, se observaron 26,11 FPS, 30,2 ms de demora media entre solicitud y presentación, p95 de 53,12 ms y 16 intervalos mayores de 50 ms entre 260. El máximo fue de 83,33 ms. En esa ventana no se registró ninguna espera de más de 2 ms en `nextDrawable`. La frecuencia de tirones no mejoró con respecto a local.3.

En Sparking! ZERO se observaron 31,03 FPS, 33,1 ms de demora media hasta la pantalla y cuatro intervalos de más de 50 ms entre 1.086 en 35 segundos. El p95 fue de 37,32 ms y el máximo de 198,50 ms. El resultado conserva parte de la mejora de la media frente a local.1, pero supera su peor intervalo registrado. Ninguna de estas pasadas confirma que se haya eliminado el congelamiento.

## Cambio de asignación de memoria en beta.7.local.5

Mullion limita el uso de la reserva compartida de buffers D3D12 a recursos que permiten contenido inicial indefinido mediante `D3D12_HEAP_FLAG_CREATE_NOT_ZEROED`. Los demás toman el camino de asignación individual. En buffers privados se evita consumir únicamente rangos vírgenes de bloques donde quedan recursos vivos. En buffers visibles para CPU se evita limpiar un rango reutilizado de forma síncrona. Las restricciones sobre los recursos compartidos y no residentes siguen vigentes. Se conservan los cambios de teselación y la presentación de local.4. No hay excepciones por ejecutable.

Una pasada por juego con los controles guardados y la misma instrumentación de local.4. El tramo de Shocker empieza 11 segundos después de la marca de presentación asociada al punto de control y dura diez segundos. El combate de Sparking! ZERO se mide desde el inicio de las entradas.

| Juego | Versión | FPS | p95 | Intervalos > 50 ms | Máximo | Media hasta pantalla | PSO nuevos |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Spider-Man | local.4 | 26,11 | 53,12 ms | 16 de 260 | 83,33 ms | 30,2 ms | 47 |
| Spider-Man | local.5 | 26,71 | 46,95 ms | 7 de 266 | 61,27 ms | 26,1 ms | 28 |
| Sparking! ZERO | local.4 | 31,03 | 37,32 ms | 4 de 1.086 | 198,50 ms | 33,1 ms | 60 |
| Sparking! ZERO | local.5 | 31,81 | 36,21 ms | 1 de 1.113 | 69,34 ms | 33,3 ms | 63 |

El cambio redujo los intervalos largos en ambas pasadas frente a local.4. En Shocker, local.1 ya había registrado entre 7 y 11 intervalos largos en esa misma ventana. La mejora más clara frente a local.1 es el tiempo desde la solicitud hasta la presentación. La huella máxima del proceso en Spider-Man fue de 8.624 MB frente a 8.539 MB en local.4. Los datos no demuestran menor consumo total de memoria. La cantidad de pipelines compilados y la ejecución del recorrido variaron.

La aplicación local incorpora la misma DLL D3D12Core que se probó en ambos juegos. WineMetal se compiló sin el registro temporal de tiempos. Se comprobaron la firma y el arranque del cargador. El paso de la explosión a 41 m se documentó con local.2. No se midió de nuevo la distancia exacta con local.5 ni se verificó una sesión prolongada en la ciudad. El congelamiento en primer plano sigue sin reproducirse.

## Empaquetado de teselación y persistencia de caché en beta.7.local.6

A partir de trazas `MULLION_DIAG=profile` y análisis del caché SQLite (`shaders_400.v193.db`) durante el balanceo de 35 s en ciudad de Spider-Man Remastered en M1 (16 GB, D3D12, Metal 3, 1440 × 900, MetalFX activo), se identificaron y corrigieron tres causas de tirones sin excepciones por ejecutable:

1. **Empaquetado de teselación hasta 16 partes por encoder** (`1a5cb824`): en lugar de cerrar y reabrir el render pass antes y después de cada draw teselado subdividido (lo que generaba 18 pases consecutivos sobre los mismos destinos 512 × 512 de cubemap y más de 37.000 splits en 35 s), `D3D12RenderEncoderData::patch_parts` acumula partes subdivididas entre draws consecutivos y sólo cierra con barrera `Ordered` al alcanzar `kMaxPatchPartsPerEncoder` (16). El mismo límite se verifica en todos los *joins* de `D3D12CommandQueue` (listas, coalescing Render/Blit y marcadores de timestamps). En traza de perfilado, los renders de cubemap teselados bajaron un 67,3 % (de 11.108 a 3.633, pasando de 18 pases consecutivos a 4).
2. **Persistencia de flags de vistas en `pipeline replay`** (`09e499b5`): `kRecordedSamplers` incluye ahora todos los flags de `kSamplerEmulations` (incluidos `NO_UNBOUND_TEXTURE` y el resto de flags de *texture views*) y `MarkViewEmulation` los registra mediante `NeedSamplerEmulations` en el almacén por ejecutable. En Spider-Man, el precalentamiento al arrancar bajó de 5.284 pipelines reconstruidos (11,8 s) a **0 pipelines (1,6 s)**; en Sparking! ZERO bajó de 118 a **0 pipelines (0,8–1,0 s)**.
3. **Topes S3-FIFO ampliados** (`09e499b5`): se elevaron los límites por defecto de reflexiones (`4096 -> 16384`), funciones retenidas (`1024 / 64 MiB -> 4096 / 128 MiB`) y memoización de digests (`8192 / 64 MiB -> 16384 / 128 MiB`).

### Mediciones en M1 (beta.7.local.6, `MULLION_FRAME_PACING=1`)

| Juego | Escena / versión | FPS | p50 | p95 | p99 | > 50 ms | > 65 ms | Máximo | Media hasta pantalla | `pipeline replay` |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| Spider-Man | Ciudad 35 s, `local.5` (2 pasadas) | 28,70–28,87 | 33,33 ms | 51,39–56,52 ms | 66,08–66,66 ms | 71–110 | 13–27 | 83,33–212,51 ms | 27,3–28,3 ms | 5.282–5.284 hechos (11,1–11,8 s) |
| Spider-Man | Ciudad 35 s, `local.6` (4 pasadas) | 28,69–29,07 | 33,33–33,44 ms | 49,74–52,47 ms | 58,21–66,66 ms | 53–78 (prom. 68,5) | 2–15 (prom. 6,5) | 78,96–169,79 ms | 24,0–28,9 ms | 0 hechos (1,6–1,7 s en régimen) |
| Spider-Man | Ciudad 35 s, `local.6` control `PACE=0` | 29,28 | 32,29 ms | 56,88 ms | 66,67 ms | 115 | 30 | 144,38 ms | 20,2 ms | 0 hechos |
| Sparking! ZERO | Combate real 80 s (`sz_user`, `local.6`) | 43,20 | 21,63 ms | 33,70 ms | 35,53 ms | 7 / 3.455 | 5 / 3.455 | 236,60 ms | 27,8 ms | 0 hechos (0,82 s) |

El control con `MULLION_FRAME_PACING=0` empeoró la regularidad en Spider-Man (30 intervalos > 65 ms frente a 2–15 con `PACE=1`), por lo que se mantiene el valor por defecto `MULLION_FRAME_PACING=1` en `WineBackend.swift`. Los tests unitarios de host (`s3fifo`, `buffer_pool`, `frame_pacing`, `pacing`, `render_pass_tile`, `olla`) pasaron todos. Queda verificar específicamente la persecución de Shocker (`< 45 m`) sobre el paquete limpio `beta.7.local.6` antes de publicar.

## Restauración de Wine/FEX estables de beta.6 en beta.7.local.7

Al probar la misión de Shocker (`slot0-s.save.backup02`) sobre `local.6` con Wine (`88a6e5af`) y FEX (`9505b583`) de `beta.7`, Spider-Man se congeló 3 de 3 veces al trepar paredes. El análisis de dos capturas `sample` (`freeze.sample.txt` y `blocked2.txt`) demostró que todos los hilos de Mullion y Metal estaban ociosos, mientras 1–2 hilos del juego giraban al 100 % de CPU dentro de un loop de física de colisión 3D GJK (`0x03705ae3` / `0x037048d3` en `Spider-Man.exe`).

Al reemplazar únicamente Wine y FEX por las revisiones estables de `beta.6` (`1364b041` y `c2e74d82`), manteniendo íntegro Mullion `09e499b5`, el congelamiento al trepar paredes desapareció por completo en una sesión manual de 2 min 21 s (`3.607` cuadros, `32,87 FPS`, `p95 = 50,00 ms`, `pipeline replay = 0` en `1,80 s`). En una validación extendida posterior de la misión completa de Shocker sobre esa misma combinación, se completaron `13.017` cuadros consecutivos trepando paredes sin ningún crash ni congelamiento. Se fijan esas revisiones en `sources.lock` para la publicación estable `v0.1.0-beta.8`.
