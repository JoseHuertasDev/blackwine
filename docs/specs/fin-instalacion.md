# Fin de instalación de EXE y MSI

En un prefijo nuevo, BlackWine espera la salida del proceso principal de Wine. Solo continúa con código cero. Una señal o un código distinto de cero se informa aunque ya existan archivos. La sesión normal sigue drenando stdout y stderr y mantiene su propia espera de hijos. El cierre de esos canales no decide cuándo registrar la app.

Después de la salida, se consulta el prefijo cada segundo. Se requieren cinco muestras consecutivas del mismo estado y una comprobación adicional tras escanear el disco.

- Sin procesos pendientes, se elige el primer candidato con puntuación no negativa que no sea un servicio conocido ni Steam WebHelper.
- Con un cliente conocido activo, se exige una única ruta de cliente en C, un PE gráfico válido y un acceso directo nuevo al mismo destino. Los PID del cliente principal deben permanecer estables. Steam admite WebHelper bajo su propio directorio bin y sus PID pueden rotar. La hoja omite el botón de apertura en este caso.
- Se ignoran los servicios conocidos salvo rundll32. Un hijo desconocido, msiexec o un listado de PID fallido o truncado interrumpen la secuencia. Un cambio de fase o de PID principal durante el escaneo invalida el resultado. Si se cancela la tarea de Swift durante el escaneo, se descarta el resultado.

La espera devuelve un único candidato al flujo existente de alta. Ni el cierre posterior del cliente ni los lectores de salida vuelven a ejecutar el alta.

## Límites

El sondeo no permite conocer el código de salida de un hijo independiente. Puede perder un proceso inaccesible, sin WINEPREFIX o iniciado tras un intervalo inactivo de cinco segundos. Un instalador que devuelve cero tras cancelar y deja archivos válidos puede parecer exitoso. Los códigos especiales de reinicio no se interpretan como éxito. Si Wine no devuelve el control, falta el acceso directo, no se reconoce la ruta o queda otro proceso desconocido, la espera puede durar hasta que se cierre el cliente. No hay un tiempo máximo que fuerce el éxito.

La indicación de cliente abierto corresponde al instante del alta. No transfiere la sesión a Biblioteca ni comprueba si ya se ve una ventana. La cancelación corresponde al instalador de Windows. «Seguir en segundo plano» deja visible la actividad en Biblioteca. La tarjeta y la barra muestran la etapa actual y permiten desplegar detalles. El reloj mide tiempo transcurrido. No se estima el porcentaje ni el tiempo restante. «Mostrar instalador» intenta activar una ventana del prefijo durante la instalación y la verificación. Volver a Biblioteca antes del alta no indica que haya terminado la instalación.

## Pruebas locales

Desde `app`, ejecutar `swift test --scratch-path .build-install-flow --jobs 2 --filter 'AppLibraryPersistenceTests|InstallationFlowTests|InstallationCompletionTests|prefixProcessClassification|desktopShortcutNameWinsOverStartMenu'`.

Las pruebas de integración usan el mismo flujo que la app desde la primera instantánea hasta el alta. Cada caso crea un directorio temporal único con su propio prefijo y su propio archivo de Biblioteca. Los archivos PE contienen solo cabeceras, sin código. Los accesos directos son datos binarios locales. El instalador, el reloj, las muestras de procesos y la creación de iconos se sustituyen por dobles. Cada caso limpia únicamente su directorio.

- Con un cliente persistente y un enlace inicialmente ilegible, el alta espera al enlace válido. Al releer el JSON hay una sola entrada con su nombre, destino, argumentos, directorio de trabajo y prefijo. La hoja ofrece cerrar sin volver a abrir el cliente.
- Un hijo activo bloquea el alta aunque el enlace ya exista. Al terminar, se respeta el nombre manual y se habilita «Abrir ahora».
- Un fallo de lanzamiento, un código 37 incluso con archivos válidos o un prefijo con solo archivos anteriores y una incorporación inválida impiden el alta.
- Se prueban las fases de progreso y la selección entre formulario, espera y éxito que consume SwiftUI. No se ejecutan AppKit ni la ventana, las notificaciones, el botón real o la navegación.
- Una ruta de Biblioteca cuyo padre es un archivo fuerza un fallo de escritura real. El flujo propaga el error y no reintenta. Tanto la instancia original como la Biblioteca recargada permanecen vacías.

### Persistencia de Biblioteca

Las altas de instaladores, carpetas y portables pasan por `AppLibrary.add`. El editor y la actualización de metadatos usan `update`. Quitar de Biblioteca usa `remove`. El host, la CLI y los accesos directos consultan la entrada por UUID.

Las tres operaciones preparan la lista siguiente bajo el bloqueo de la instancia, guardan el JSON con la escritura atómica existente y solo entonces publican la lista en memoria. Si el guardado lanza un error, la instancia conserva el estado anterior. Las pruebas bloquean el destino de una Biblioteca temporal ya poblada, comprueban las tres operaciones fallidas y reintentan el alta tras restablecer el destino. Se verifica el contenido en memoria y al recargar.

Se mantienen las reglas previas. Dos UUID distintos pueden compartir nombre y ejecutable. Cada alta exitosa agrega una fila, incluso si se repite el UUID. La búsqueda y la actualización usan la primera coincidencia. Actualizar un UUID ausente no crea una entrada y eliminar un UUID quita todas sus coincidencias. Reintentar tras una escritura fallida produce una sola alta. Repetir un alta que ya tuvo éxito puede duplicarla.

El bloqueo protege una instancia. No coordina escritores independientes ni recupera un JSON dañado. El cambio no revierte operaciones externas como generar un acceso directo, crear un prefijo o enviarlo a la Papelera. Quitar de Biblioteca informa de los fallos de guardado antes de tocar los archivos. La limpieza posterior puede fallar por separado. Una actualización de metadatos como la última apertura puede seguir fallando sin aviso. La corrección se puede revertir por separado en `AppLibrary.swift` y sus pruebas, sin migrar datos.

### Qué falta comprobar con Steam

Se necesita observar la salida efectiva del proceso de Wine, la herencia de los canales de salida, los PID y rutas que macOS deja inspeccionar durante la actualización, y los accesos directos reales del instalador. Falta verificar que el login permanezca abierto mientras la hoja se cierra, que se pueda volver a Biblioteca y que el cierre posterior no repita el alta. Las pruebas locales no crean un acceso de macOS ni ejercitan el motor.

## Protocolo manual pendiente de autorización

### Preparación y aislamiento

1. Coordinar una ventana sin capturas ni otras pruebas. Acordar quién opera la interfaz y autorizar expresamente la apertura de la build de prueba, el instalador y el cliente, así como el cierre normal de esas instancias al terminar.
2. Usar un entorno de macOS descartable ya preparado, compatible con BlackWine y separado del entorno habitual. Debe tener su propio directorio de usuario, motor listo, Biblioteca vacía y ningún volumen de juegos, carpeta personal o perfil compartido. Usar una build identificada que incluya esta corrección, sin reemplazar la instalada. Si pide instalar o actualizar el motor, detener la prueba.
3. Partir de un entorno limpio por caso. Registrar versión de macOS, identificación de la build y del instalador, hora y conteo inicial. Usar el mismo EXE de Steam de la reproducción, disponible como copia de prueba de solo lectura, y red para el actualizador. Para las pruebas por etapas y de error, disponer de instaladores de prueba confiables con comportamiento y código de salida conocidos. Marcar como pendiente cualquier caso sin esos recursos.
4. Desde BlackWine seleccionar el EXE, elegir «Instalar en esta Mac», asignar un nombre único como BW-QA-01 y desmarcar «Agregar a mis Aplicaciones» si aparece. En el laboratorio está oculto. Mantener los accesos directos de Windows del instalador. No iniciar sesión, importar bibliotecas, cambiar perfiles ni abrir juegos. Si el instalador propone una ruta existente o aparece información personal, detenerse.

### Casos y criterios

Repetir un caso exitoso en segundo plano. Verificar que la barra siga visible al cambiar de sección, que el resultado permita localizar la ficha y que reaparezca una sola vez al recargar la Biblioteca.

| Caso | Acciones del operador | Resultado esperado |
| --- | --- | --- |
| A · Steam con inicio automático | Completar el setup con Run Steam marcado. Dejar que se actualice. Mantener abierto el login vacío. Al aparecer el éxito, pulsar «Cerrar» en BlackWine. | Se puede volver a Biblioteca con Steam abierto. Hay una entrada con el nombre elegido y un solo aviso de alta en la hoja. No se ofrece una segunda apertura. Tras cerrar normalmente el cliente de prueba y esperar 15 s, sigue habiendo una entrada y no se repite el alta. |
| B · Steam sin inicio automático | Repetir en limpio con Run Steam desmarcado. Cerrar la hoja sin pulsar «Ver juegos». | Una entrada, «Ver juegos» disponible y ningún arranque iniciado por BlackWine. |
| C · Instalador por etapas | Usar un bootstrapper que sale con cero, deja un acceso directo temprano y delega en un hijo con salida independiente. Mantener la segunda etapa abierta 15 s y luego completarla. | Mientras el hijo está activo no se anuncia éxito. Al terminar aparece una sola entrada con el destino final. |
| D · Fallo del proceso principal | Usar el instalador de prueba que deja un ejecutable válido y sale con código 37. | El mensaje conserva 37. No hay éxito ni alta, aunque existan archivos parciales. |
| E · Cancelación manual | Cancelar desde el instalador de Windows antes de copiar archivos. | No aparece una entrada. Se informa el error del instalador o la ausencia de una app válida si devolvió cero. |

Anotar por caso las horas de fin del setup, cambio de mensaje, login si corresponde, aviso de éxito o error, retorno a Biblioteca y cierre del cliente. Registrar conteo final y texto del error sin credenciales. El aviso puede preceder al login. En A, si 60 s después del login estable y del cierre del setup sigue bloqueado, registrar la incidencia **antes** de cerrar Steam. Ese plazo es de observación y no activa un éxito automático. Si solo avanza al cerrar el cliente, el caso falla. No reintentar sobre el mismo prefijo.

### Reversión

El operador cierra normalmente solo las instancias de prueba autorizadas y vuelve al entorno original. Si una no responde, no forzar su cierre. Dejar el entorno aislado para revisión y coordinar su descarte por separado. No borrar entradas o prefijos del entorno habitual. Cancelar el setup no revierte el prefijo que BlackWine ya guardó al iniciar. Desmarcar el acceso de macOS tampoco aísla Biblioteca. Sin entorno descartable no se garantiza una prueba reversible.

Para revertir el código, deshacer solo los cambios de instalación en AppModel, InstallSheet, AppInstaller, LaunchSession y PrefixProcessInspector junto con InstallationCompletion, InstallationFlow y sus pruebas. Esto restablece la espera por waitForExit del setup. No hay migración ni cambios de formato que revertir en los prefijos o la biblioteca.
