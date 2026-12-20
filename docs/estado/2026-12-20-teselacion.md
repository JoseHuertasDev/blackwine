# Teselación y presentación en Metal

[Mullion](https://github.com/JoseHuertasDev/mullion/compare/d1d022b5c44c3735cf10bd1d8102c9fe8b1f03a3...c97064c5ad6c18414ff5ebb4b93739f58f359307) limita a 16 partes por encoder los dibujos grandes de teselación que ya subdivide por instancias y pueden separarse sin romper dependencias. El compilador agrupa parches triangulares consecutivos de la misma plantilla conservando geometría, orden e identificadores. La versión de la caché pasa de 192 a 193. La primera carga puede tardar más.

En M1, M2 y M3, BlackWine activa la presentación espaciada para juegos con un runtime que admite D3D12. El reloj se aplica a presentaciones inmediatas y se omite al solicitar generación de cuadros. Cada capa reserva como máximo un intervalo medio de cuadro, con un límite de 22 ms de espera programada. La demora total hasta la pantalla puede ser mayor. Para priorizar la respuesta de los controles, definir `MULLION_FRAME_PACING=0` en el entorno del juego y volver a abrirlo.

## Mediciones en M1

El ensayo de triángulos pasó de 42,74 a 29,16 ms de mediana por tanda en 24 muestras por versión, con los mismos píxeles de referencia. La mejora corresponde a esa carga de geometría.

Al girar la cámara en la misma calle, con el cambio de estabilidad se midieron 50 intervalos de más de 50 ms entre 2.586. Con los tres cambios hubo 7 entre 3.364 en las primeras dos pasadas, incluida una pausa de 633 ms cuya causa quedó abierta. En dos repeticiones con la caché caliente hubo 0 entre 2.617. La demora media desde el envío a Metal hasta la pantalla fue de 18,9 ms con el cambio de estabilidad y 41,4 ms en las repeticiones. La medición excluye el tiempo anterior al envío, incluido el del control.

En movimiento por la ciudad hubo 4 intervalos de más de 50 ms entre 1.063. La duración de las pasadas, la carga de compilación y el tráfico variaron. Quedan pendientes las sesiones largas y la validación en M2 y M3.
