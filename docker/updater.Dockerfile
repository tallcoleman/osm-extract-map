# syntax=docker/dockerfile:1

# Base image pinned by digest; the tag is kept beside it for reading.
ARG NODE_IMAGE=node:22.24.0-alpine@sha256:83d923b3c7447fd998cbada9d918d67f64efc7375a104f4ce681f0e8cd496400

FROM ${NODE_IMAGE} AS deps
WORKDIR /app
COPY package.json package-lock.json ./
# npm skips an optional platform package quietly if its download fails, and the
# broken layer would then be cached. Loading each native tool here fails the step instead.
RUN npm ci --ignore-scripts --no-audit --no-fund \
 && node -e 'require("lightningcss"); require("rolldown")' \
 && npx tsc -v && npx oxlint --version

# Same test stage as web.Dockerfile: a failing check or test blocks the build.
FROM deps AS test
COPY . .
RUN npm run check && npm run test:coverage && touch /tested

# supercronic from a pinned release, checked against the SHA1 published with it
# (and the SHA-256 GitHub records for the asset). The build fails on a mismatch.
FROM ${NODE_IMAGE} AS supercronic
ARG TARGETARCH
ARG SUPERCRONIC_VERSION=v0.2.52
RUN set -eu; \
    case "$TARGETARCH" in \
      amd64) sha1=ceb24d8f00dd413eae87e7ff0b3b10d065acbf98; sha256=e618162b8c48b42027460defcfebf68349011c99c65e263a9965623a035be48f ;; \
      arm64) sha1=142ec4bf0bbea1aef833ff03a2e720734d3e6d3f; sha256=24b5a952bd025cb4d49f900b9c68e3d7c525e155296b08457cb9bc6514be2a1d ;; \
      *) echo "No supercronic checksum for $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    wget -q -O /supercronic "https://github.com/aptible/supercronic/releases/download/${SUPERCRONIC_VERSION}/supercronic-linux-${TARGETARCH}"; \
    echo "$sha1  /supercronic" | sha1sum -c -; \
    echo "$sha256  /supercronic" | sha256sum -c -; \
    chmod 755 /supercronic

FROM ${NODE_IMAGE}
ENV NODE_ENV=production \
    DATA_DIR=/data \
    CACHE_DIR=/cache \
    CRON_SCHEDULE="0 3 * * 1"
WORKDIR /app
COPY package.json package-lock.json ./
# Alpine security fixes released after the pinned image was built are picked up at every build.
# The runtime calls node directly, so drop the bundled package managers and their dependencies.
RUN apk upgrade --no-cache \
 && npm ci --omit=dev --ignore-scripts --no-audit --no-fund && npm cache clean --force \
 && rm -rf /usr/local/lib/node_modules /opt/yarn-* /root/.npm \
      /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack \
      /usr/local/bin/yarn /usr/local/bin/yarnpkg
COPY shared ./shared
COPY updater ./updater
# Tests and one-off exploration scripts don't ship.
RUN rm -rf updater/explore && find updater shared -name '*.test.ts' -delete
COPY --from=supercronic /supercronic /usr/local/bin/supercronic
COPY --chmod=755 docker/updater-entrypoint.sh /usr/local/bin/updater-entrypoint.sh
COPY docker/updater-healthcheck.mjs /usr/local/lib/updater-healthcheck.mjs
# Depending on the test stage makes BuildKit run it (it skips unused stages).
COPY --from=test /tested /tested
# Volume mount points, owned by node so new named volumes are too.
RUN mkdir -p /data /cache && chown node:node /data /cache
USER node
ENTRYPOINT ["updater-entrypoint.sh"]
