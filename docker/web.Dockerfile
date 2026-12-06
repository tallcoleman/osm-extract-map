# syntax=docker/dockerfile:1

# Base images are pinned by digest; the tag is kept beside it for reading.
# Update them deliberately (see docs/implementation-plan.md, Deployment).
ARG NODE_IMAGE=node:22.23.5-alpine@sha256:4e5e4d771c83a7427bf92fa7706b43a3bb0e0374ff2583319a4af2e46e05e694
ARG NGINX_IMAGE=nginx:1.30.8-alpine@sha256:8eb04fe3b385090e9aa02961f77398ad09b6bf33ab07f6669a5bb7acce22c0d3

FROM ${NODE_IMAGE} AS deps
WORKDIR /app
COPY package.json package-lock.json ./
# npm skips an optional platform package quietly if its download fails, and the
# broken layer would then be cached. Loading each native tool here fails the step instead.
RUN npm ci --ignore-scripts --no-audit --no-fund \
 && node -e 'require("lightningcss"); require("rolldown")' \
 && npx tsc -v && npx oxlint --version

# Same test stage as updater.Dockerfile: a failing check or test blocks the build.
FROM deps AS test
COPY . .
RUN npm run check && npm run test:coverage && touch /tested

FROM deps AS build
COPY . .
# Depending on the test stage makes BuildKit run it (it skips unused stages).
COPY --from=test /tested /tested
# Builds index.html only: the phase 2 debug map (web/debug.html) is never in dist/.
RUN npm run build && test ! -e web/dist/debug.html

FROM ${NGINX_IMAGE}
# Alpine security fixes released after the pinned image was built (openssl, zlib,
# libxml2, busybox...) are picked up here at every build.
RUN apk upgrade --no-cache && apk add --no-cache jq
COPY docker/nginx.conf /etc/nginx/conf.d/default.conf
# A template: the entrypoint writes the served snippet at every start, adding the
# analytics origin to the CSP. The default here (no analytics) covers a start without it.
COPY docker/security-headers.conf /etc/nginx/security-headers.template.conf
RUN mkdir -p /etc/nginx/snippets \
 && sed 's/ __ANALYTICS_ORIGIN__//g' /etc/nginx/security-headers.template.conf > /etc/nginx/snippets/security-headers.conf
# The nginx image runs executable *.sh files in /docker-entrypoint.d/ before starting.
COPY --chmod=755 docker/web-entrypoint.sh /docker-entrypoint.d/40-runtime-config.sh
COPY --from=build /app/web/dist /usr/share/nginx/html
# The entrypoint writes the served index.html from this copy at every start
# (adding the SITE_URL link preview tags and the Umami script), so changed
# settings take effect.
RUN mv /usr/share/nginx/html/index.html /usr/share/nginx/index.template.html
# Mount point for the data volume. Owned by the updater's node user (uid 1000), so
# the volume is writable by the updater even if this container creates it first.
RUN mkdir -p /srv/data && chown 1000:1000 /srv/data
