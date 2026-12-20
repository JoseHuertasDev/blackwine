# Serie experimental de memoria y renderizado

Los cambios se aplican sobre los commits de [sources.lock](../sources.lock). Las técnicas están adaptadas a las API de Wine, FEX y Mullion. El runtime instalado y las compilaciones normales siguen usando las fuentes que tengan preparadas. Los parches no se aplican automáticamente.

## Probar en una instalación aislada

Usar un BW_HOME independiente con los repositorios y toolchains preparados por bootstrap. Ejecutar desde la raíz de BlackWine. La comprobación acepta repositorios que contengan los commits fijados aunque tengan otra revisión activa. La aplicación requiere checkouts limpios en esos commits y deja los cambios en el índice de cada componente.

```zsh
export BW_HOME="$HOME/.blackwine-perf"
scripts/bootstrap.sh
scripts/perf-patches.sh --check
scripts/perf-patches.sh --apply
scripts/test-perf-metal.sh
python3 -m unittest tools/perf/bandwidth/test_bandwidth.py
```

Para preparar un solo componente, añadir wine, fex o mullion tras --check o --apply. Respetar el orden numérico dentro de cada repositorio. Algunas pruebas y cabeceras comparten contexto. No repetir bootstrap sobre las fuentes modificadas. Compilar después con los scripts del proyecto y conservar un runtime sin parches para comparar.

## Qué comparar

- Wine libera páginas interiores sin mover punteros y agrupa asignaciones pequeñas por hilo. Medir memoria residente, latencia de asignación y liberaciones desde otro hilo.
- FEX selecciona TSO por proceso y lo activa por hilo. La reducción de barreras afecta especialmente al modo por software. Probar ambos modos y verificar el orden de memoria antes de comparar tiempos.
- Mullion reutiliza buffers y recursos de escalado, limita cachés de shaders y pipelines, agrupa copias y evita trabajo redundante en mapeos y pases de render. La caché JIT de CPU de FEX queda fuera de S3-FIFO.
- El streaming automático de texturas Metal es experimental y requiere MULLION_SPARSE_STREAMING=1. Verificar contenido y residencia bajo presión de memoria. La gestión explícita de tiles D3D12 sigue las solicitudes del juego.
- [Medición de ancho de banda](../tools/perf/bandwidth/README.md) y [pruebas de sesiones](../tools/perf/bench-session.sh).

Usar la misma escena, resolución y configuración térmica. Separar caché fría y caliente, alternar las ejecuciones y comparar tiempos de cuadro p50, p95 y p99 junto con memoria máxima y errores visuales. Las pruebas unitarias y los microbenchmarks no predicen los FPS de un juego.
