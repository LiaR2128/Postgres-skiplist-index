MODULES = pg_skiplist
EXTENSION = pg_skiplist
DATA = pg_skiplist--1.2.sql pg_skiplist--1.1--1.2.sql
REGRESS = pg_skiplist

PG_CONFIG = pg_config
PGXS := $(shell $(PG_CONFIG) --pgxs)
include $(PGXS)
