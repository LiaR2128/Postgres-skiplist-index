FROM postgres:18.7

RUN apt-get update && \
    apt-get install -y --no-install-recommends build-essential postgresql-server-dev-18=$PG_VERSION && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /usr/src/pg_skiplist
COPY . .
RUN make && make install
