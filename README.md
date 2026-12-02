# Postgres-skiplist-index

Extensión en C para PostgreSQL 18 que implementa una **Skip List** (Pugh, 1990) en memoria y la expone mediante funciones SQL. Proyecto del curso CS272 Bases de Datos II (UCSP).

- **Autores:** Edison Cama Choque y Fiorella Mariana Flores Jiménez.
- **Etapa I:** la extensión, su comparación con el escaneo secuencial y con el B-tree nativo (3 datasets, 3 tamaños, 4 cargas).
- **Etapa II:** el mismo estudio con el rango devolviendo filas y un escenario distribuido de 3 nodos PostgreSQL con latencias simuladas, 2 estrategias de fragmentación, caída de nodo, cambio de carga y medición de la transferencia de datos.
- **Informe:** `docs/Informe_Skip_List_Etapas_I_y_II.pdf`.
- **Datos crudos de todas las mediciones del informe:** carpeta `resultados/`.

## Requisitos y versiones

| Componente | Versión usada |
|---|---|
| PostgreSQL | **18.7** (imagen `postgres:18.7`, paquete Debian 18.7-1.pgdg13+5) en todos los experimentos de nodo único y en los tres nodos. |
| Docker | Docker Desktop 29.9.3 (10 CPU y unos 7,75 GiB de memoria para la máquina virtual) |
| Equipo | Apple M1 Pro, macOS, arquitectura arm64 |
| Compilador | `gcc` de la imagen (paquetes `build-essential` y `postgresql-server-dev-18`), compilación mediante PGXS |

Todo lo demás (PostgreSQL, `pgbench`, `tc`, `postgres_fdw`) viene en las imágenes. No hace falta instalar nada en el anfitrión salvo Docker.

## Alcance de la extensión
Estructura en memoria por sesión (backend), con inserción, búsqueda puntual, búsqueda por rango (cuenta) y reemplazo de valor en claves duplicadas. **Fuera de alcance:** concurrencia completa, WAL/recuperación, VACUUM, estimación de costos del planificador, integración como método de acceso (`CREATE INDEX ... USING`).

## Funciones SQL
| Función | Descripción |
|---|---|
| `skiplist_init()` | Crea (o reinicia, liberando la anterior) la estructura. Semilla fija 42. |
| `skiplist_insert(key int4, value int4)` | Inserta; si la clave existe, reemplaza el valor. Retorna `true`. |
| `skiplist_search(key int4)` | Retorna el valor o `NULL` si la clave está ausente. |
| `skiplist_count()` | Número de claves distintas almacenadas. |
| `skiplist_check()` | Verifica invariantes (orden estricto, tamaño, niveles superiores). |
| `skiplist_range_count(lo int4, hi int4)` | Cuenta las claves k con lo ≤ k ≤ hi (descenso hasta `lo` y recorrido del nivel 0). |
| `skiplist_range(lo int4, hi int4)` | Igual que la anterior, pero devuelve las filas `(key, value)` en orden (funcion que devuelve conjuntos). Es la que usa W4. |
| `skiplist_bytes()` | Memoria reservada por la estructura (bytes), usada como tamaño del índice. |

Parámetros: `MAX_LEVEL = 20`, `p = 0.5`.

## Construcción y uso (Docker)
```bash
docker build -t pg-skiplist-etapa2 .
docker run -d --name pgsl -e POSTGRES_PASSWORD=pw pg-skiplist-etapa2
docker exec -it pgsl psql -U postgres
```
```sql
CREATE EXTENSION pg_skiplist;
SELECT skiplist_init();
SELECT skiplist_insert(5, 50);
SELECT skiplist_search(5);   -- 50
SELECT skiplist_count();     -- 1
```
> El estado vive en el backend: todas las llamadas deben hacerse en la misma sesión.

## Pruebas de regresión
```bash
docker exec -e PGUSER=postgres -w /usr/src/pg_skiplist pgsl make installcheck
```
Debe terminar con `All 1 tests passed`.

## Etapa I y II (nodo único): evaluación de índices
Un experimento (dataset, tamaño, repeticiones):
```bash
docker exec -e PGUSER=postgres -w /usr/src/pg_skiplist pgsl bash bench/run_experiment.sh d2 100000 5 postgres
```
Toda la evaluación (D1, D2 y D3 con N = 100 000, 500 000 y 1 000 000), en segundo plano:
```bash
docker exec -d -e PGUSER=postgres -w /usr/src/pg_skiplist pgsl bash -c "mkdir -p results && bench/run_all.sh 5 postgres > results/run_all.log 2>&1"
docker exec pgsl tail -n 5 /usr/src/pg_skiplist/results/run_all.log     # ver el avance
docker cp pgsl:/usr/src/pg_skiplist/results ./results_docker            # al terminar
```
- **Datasets:** D1 enteros secuenciales 1..N. D2 enteros únicos aleatorios en 1..10 000 000, `setseed(0.42)`. D3 los mismos datos de D2 con consultas W1 de distribución Zipf (s = 1, transformada inversa).
- **Cargas:** W1 10 000 claves existentes. W2 10 000 claves ausentes. W3 inserciones del 10 % de N (D1: claves consecutivas; D2: aleatorias). W4 1 000 consultas de rango con selectividad ≈ 0,1 % del dominio. W1z 10 000 consultas Zipf (solo D3).
- **Variantes:** sin índice, B-tree y skip list, con los mismos datos y claves.
- **Instrumentos:** búsqueda, inserción y rango con `EXPLAIN (ANALYZE, TIMING OFF)` (`Execution Time`). Construcción con `clock_timestamp()` alrededor de `CREATE UNIQUE INDEX` y de la carga de la skip list. Tamaño: `pg_relation_size` del índice y `skiplist_bytes()`.
- **Repeticiones:** la repetición 0 es de calentamiento (se descarta) y se miden 5. Se reporta la mediana con mínimo y máximo.
- **Variante sin índice:** cada clave de W1, W2 y W1z exige un escaneo completo, por lo que se miden las primeras `NOIDX_KEYS` (1 000 por defecto) de las mismas 10 000 claves y se compara el tiempo por operación. Se puede medir completa con `NOIDX_KEYS=10000`.
- **Salidas** en `results/`: `results_<ds>_N<N>.csv`, `metrics_<ds>_N<N>.csv`, `check_<ds>_N<N>.log` y `resumen_<ds>_N<N>.txt`.

### Protocolo final de la evaluación de índices

`bench/run_experiment.sh` ejecuta `VACUUM (ANALYZE)` sobre la tabla del B-tree tras crear el indice (`VAC=1`, por defecto), como haria autovacuum en una tabla real. Con `VAC=0` se reproduce el estado "recien cargada, sin mapa de visibilidad", en el que los Index Only Scan leen el heap por fila y el rango del B-tree resulta ~2x mas lento. El rango de la skip list usa `skiplist_range` (devuelve filas) y se valida contra el B-tree por conteo y por suma de claves.

## Estructura
```
pg_skiplist.c  pg_skiplist--1.2.sql  pg_skiplist--1.1--1.2.sql  pg_skiplist.control  Makefile  Dockerfile
sql/ expected/        pruebas de regresión (pg_regress)
bench/                generadores de datos y cargas (run_experiment.sh, run_all.sh, run_w4_rows.sh)
dist/                 parte distribuida: docker-compose, scripts de carga, medición y análisis
resultados/           datos crudos de las mediciones citadas en el informe
docs/                 informe en PDF
```

## Etapa II (parte distribuida)

La carpeta `dist/` contiene todo lo necesario. Tres contenedores (`nodea`, `nodeb`, `nodec`, IP 172.28.0.11 a .13) con PostgreSQL 18.7 y la extensión. Las latencias se emulan con `tc netem` (A-B 20 ms, A-C 40 ms y B-C 25 ms por sentido) y las consultas entre nodos usan `postgres_fdw` con particionamiento declarativo (particiones locales y foráneas).

### Esquema y estrategias

Cuatro relaciones: `clientes` (100 000), `productos` (10 000), `pedidos` (250 000) y `detalle_pedido` (1 000 000, la relación principal).

| Estrategia | Fragmentación | Ubicación | Replicación |
|---|---|---|---|
| E1 (esquema `e1`) | Horizontal por región (`id mod 3`) en clientes, pedidos y detalle | La región r en el nodo r | `productos` completo en los tres nodos |
| E2 (esquema `e2`) | Horizontal por rango de id de pedido (pedidos y detalle) | Tres rangos consecutivos en A, B y C (el último abierto) | Ninguna. `clientes` y `productos` solo en A |

Carga de trabajo (`dist/workload/`): 70 % de lecturas (R1 consulta por id, R2 historial de cliente con join, R3 rango de 500 pedidos, R4 ventas de un producto) y 30 % de escrituras (W1 nuevo pedido con 4 líneas, W2 cambio de estado, W3 cambio de precio). Se ejecuta con `pgbench`, 4 clientes, corridas de 20 s, una repetición de calentamiento descartada y 5 medidas.

### Reproducir

Desde la carpeta `dist/`, en este orden:

```bash
docker compose up -d --build          # construye la imagen y levanta los 3 nodos
./latency.sh apply                    # aplica las latencias (tc netem)
./verify_dist.sh results_dist/verificacion   # conteos, RTT y planes (opcional, lo repite run_all_dist.sh)
./setup_all.sh                        # crea esquemas y carga los datos en los 3 nodos
caffeinate -dimsu ./run_all_dist.sh results_dist < /dev/null   # toda la evaluación (varias horas)
```

`caffeinate` es de macOS y evita que la laptop se suspenda. En Linux se omite. Variables útiles: `REPS` (por defecto 5), `SECS` (por defecto 20) y `QUICK=1` para una prueba corta de humo (no usar para resultados).

`run_all_dist.sh` ejecuta, en orden: verificación de latencias, carga base (estrategia x variante sin índice o B-tree x coordinador), cambio de carga (5 repeticiones), caída de nodo (5 pruebas independientes por escenario), y operaciones locales y remotas con la skip list. Es reanudable en las partes que ya tienen salida. Las mediciones finales del informe se obtuvieron en dos pasadas: la carga base con `run_all_dist.sh` y, después, las operaciones locales, el cambio de carga y la caída con `run_reps_extra.sh` (misma lógica, con las 5 repeticiones, unos 65 minutos).

Mediciones adicionales:

| Script | Qué mide |
|---|---|
| `collect_env.sh <dir>` | Versiones, memoria de PostgreSQL, opciones del FDW, clientes y latencias, en `entorno.txt` |
| `transfer_test.sh <dir> [reps] [k]` | Bytes por consulta entre nodos (contadores de `eth0` del nodo A) y filas que devuelve cada `Foreign Scan` |
| `microbench/skiplist_cache.c` | Microbenchmark en C de la skip list fuera de PostgreSQL (inserción secuencial contra aleatoria) y latencia de memoria por tamaño |
| `run_extras.sh <dir>` | Ejecuta los tres anteriores |
| `update_extension.sh` | Solo si los nodos ya estaban corriendo con la versión 1.1. Actualiza la extensión a la 1.2. Con una imagen construida desde este repositorio no hace falta |

Notas de diseño que conviene conocer:

- Los archivos de carga (`workload/`, `local/`, `transfer/`) se copian a `/tmp/distsync` dentro de cada contenedor en cada ejecución (`sync_dist` en `lib.sh`). Así los scripts usan siempre los de la carpeta desde la que se lanzan, y no los de la carpeta donde se levantó `docker compose`.
- La skip list vive en la memoria de una sesión y el planificador no la conoce, por lo que no participa en consultas distribuidas. Solo se evalúa en las operaciones locales (`local_ops.sh`).
- `VAC=1` (por defecto) ejecuta `VACUUM (ANALYZE)` sobre el fragmento local antes de medir el B-tree, igual que haría el autovacuum. Las tablas distribuidas no se procesan con `VACUUM`.

## Mapa de resultados

| Carpeta | Contenido | Sección del informe |
|---|---|---|
| `resultados/etapa1_indices/` | Evaluación de índices en nodo único (D1, D2, D3 x N = 100 000, 500 000, 1 000 000), con `VACUUM` y `skiplist_range` devolviendo filas | 6 |
| `resultados/sensibilidad_sin_vacuum/` | Rango sin `VACUUM` en el B-tree (análisis de sensibilidad) | 6.2 |
| `resultados/distribuido/base/` | Carga base 70/30 (latencia por transacción y transacciones por segundo) | 8.1 y 8.2 |
| `resultados/distribuido/local/` | Operaciones locales (sin índice, B-tree, skip list) y acceso remoto | 8.3 |
| `resultados/distribuido/cambio/` | Cambio de carga, fases F0 a F3, 5 repeticiones | 8.4 |
| `resultados/distribuido/caida_r1 .. caida_r5/` | Caída de nodo, 5 pruebas independientes | 8.5 |
| `resultados/transferencia/` | Bytes por consulta entre nodos y planes de ejecución | 8.6 |
| `resultados/extras/` | Entorno, latencias, transferencia y microbenchmark de caché | 7, 8.6 y 9 |

## Resultados principales

- **Un nodo (D2, 1 000 000 de claves, mediana):** búsqueda de claves existentes 1,335 µs en el B-tree y 1,133 µs en la skip list. Con claves ausentes, 1,100 y 1,123 µs. En inserciones, 2,353 y 1,369 µs. En el rango con filas, 159,0 y 188,8 µs. Construcción: 171 ms el B-tree y 661 ms la skip list. Tamaño: 22,5 MB y 50,3 MB. Sin índice, la búsqueda cuesta miles de veces más.
- **Distribuido:** la latencia de red domina. Un acceso a otro nodo cuesta unos 251 ms, miles de veces una búsqueda local indexada, por lo que el B-tree casi no cambia el rendimiento de la carga completa. Ninguna estrategia gana en todo. La caída de un nodo bloquea las consultas durante unos 18 s después del reinicio del nodo y casi no produce errores. En el rango local con filas, el B-tree es unas 1,4 veces más rápido que la skip list (0,096 ms contra 0,131 ms).

Las cifras completas, con mínimos y máximos, están en el informe.

## Limitaciones

Memoria por sesión (sin WAL, sin concurrencia, sin estimación de costos del planificador), tres nodos que comparten una sola máquina, latencias emuladas en los paquetes de salida y fragmentos sin `VACUUM` en la parte distribuida. El detalle está en la sección 10 del informe.

## Declaración de código externo y uso de IA

- **Código base:** el código inicial de la extensión y el borrador del informe de la Etapa I son de autoría propia de Edison Cama Choque y Fiorella Mariana Flores Jiménez.
- **Algoritmo:** sigue el pseudocódigo de Pugh (1990). No se copió código de implementaciones de terceros.
- **Documentación y API:** las funciones de la API de PostgreSQL (incluida la de funciones que devuelven conjuntos, `funcapi.h`), `postgres_fdw`, `pgbench` y `tc netem` se usaron según su documentación oficial.
- **Herramienta de IA:** se utilizó **Claude (Anthropic)**, y ninguna otra herramienta de IA, como apoyo en tres tareas acotadas, que fueron corregir errores que aparecieron durante las pruebas del código y de los scripts, ayudar con el formato de las tablas del informe y verificar que las cifras y el texto coincidieran con los archivos de salida. El equipo escribió el código y el informe, ejecutó todas las mediciones en sus propios equipos y revisó cada resultado.
- **Verificación:** el equipo ejecutó todas las mediciones en sus propias máquinas y revisó el código y los resultados.

