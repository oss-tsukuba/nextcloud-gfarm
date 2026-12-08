# Minimal Gfarm file system (gfmd + gfsd + PostgreSQL) in one container
# for the regression test on GitHub Actions.  Not for production.
FROM debian:trixie-slim

ARG GFARM_SRC_URL=https://github.com/oss-tsukuba/gfarm/archive/refs/tags/2.8.13.tar.gz

RUN apt-get update \
  && apt-get install -y --no-install-recommends \
     ca-certificates curl build-essential pkg-config libssl-dev libpq-dev \
     postgresql postgresql-client procps openssl \
  && cd /root \
  && curl -fsSL -o gfarm.tar.gz "${GFARM_SRC_URL}" \
  && mkdir gfarm && tar xf gfarm.tar.gz -C gfarm --strip-components=1 \
  && cd gfarm \
  && ./configure --without-openldap --disable-check-python-mod \
  && make -j "$(nproc)" \
  && make install \
  && ldconfig \
  && cd /root && rm -rf gfarm gfarm.tar.gz \
  && apt-get purge -y build-essential pkg-config \
  && apt-get autoremove -y \
  && apt-get clean && rm -rf /var/lib/apt/lists/*

COPY entrypoint.sh /entrypoint.sh
RUN chmod 755 /entrypoint.sh

EXPOSE 601 600
ENTRYPOINT ["/entrypoint.sh"]
