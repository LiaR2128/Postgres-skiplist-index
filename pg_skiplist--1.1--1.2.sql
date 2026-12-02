-- Actualizacion de pg_skiplist 1.1 a 1.2: agrega skiplist_range, que devuelve las filas (key, value) del intervalo.
\echo Use "ALTER EXTENSION pg_skiplist UPDATE TO '1.2'" para cargar este archivo. \quit
CREATE FUNCTION skiplist_range(lo int4, hi int4) RETURNS TABLE (key int4, value int4)
AS 'MODULE_PATHNAME', 'pg_skiplist_range'
LANGUAGE C STRICT;
