ARG PROXY_RUNTIME=1
ARG CAPTCHA_RUNTIME=1
ARG GRAMMAR_RUNTIME=0

FROM --platform=$BUILDPLATFORM golang:1.26-bookworm AS build
ARG VERSION=dev
ARG TARGETOS=linux
ARG TARGETARCH=amd64
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY main.go ./
COPY internal ./internal
COPY src/web ./src/web
RUN CGO_ENABLED=0 GOOS=${TARGETOS} GOARCH=${TARGETARCH} go build -trimpath -ldflags="-s -w -X main.version=${VERSION}" -o /out/zcode2api .

FROM docker.io/metacubex/mihomo:v1.19.33@sha256:9211361a3ed85305383288d38c05e85862d6d5a590c10007c37fc059cca82e9c AS mihomo-runtime

FROM --platform=$BUILDPLATFORM node:22-bookworm-slim AS playwright-driver
WORKDIR /playwright
RUN npm install --no-save --ignore-scripts --no-audit --no-fund playwright-core@1.58.2 \
    && rm -rf /root/.npm \
       /playwright/node_modules/playwright-core/types \
       /playwright/node_modules/playwright-core/lib/vite \
       /playwright/node_modules/playwright-core/README.md

FROM debian:bookworm-slim AS runtime-base
ARG GRAMMAR_RUNTIME=0
WORKDIR /app
COPY grammar_python/requirements.txt ./grammar_python/
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates tzdata \
    && case "$GRAMMAR_RUNTIME" in \
         0) ;; \
         1) apt-get install -y --no-install-recommends python3 python3-venv \
           && python3 -m venv /app/grammar_python/.venv \
           && /app/grammar_python/.venv/bin/python -m pip install --no-cache-dir --only-binary=:all: -r /app/grammar_python/requirements.txt \
           && apt-get purge -y --auto-remove python3-venv ;; \
         *) echo 'GRAMMAR_RUNTIME must be 0 or 1' >&2; exit 1 ;; \
       esac \
    && rm -rf /var/lib/apt/lists/* /var/cache/apt/* /usr/share/doc/* /usr/share/man/* /usr/share/info/* /usr/share/locale/*
COPY --from=build /out/zcode2api /usr/local/bin/zcode2api
ENV ZCODE2API_DATA_DIR=/app/data \
    ZCODE2API_HOST=0.0.0.0 \
    ZCODE2API_WEB_PORT=6789 \
    ZCODE2API_GATEWAY_PORT=6780
VOLUME /app/data
EXPOSE 6789 6780
HEALTHCHECK --interval=30s --timeout=5s --start-period=15s \
  CMD ["zcode2api", "--healthcheck", "auto"]
CMD ["zcode2api", "--root", "/app"]

FROM runtime-base AS captcha-0

FROM runtime-base AS captcha-1
ENV PLAYWRIGHT_BROWSERS_PATH=/app/ms-playwright
COPY --from=playwright-driver /playwright/node_modules /app/node_modules
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       nodejs \
       libnspr4 libnss3 libdbus-1-3 libexpat1 libfontconfig1 libglib2.0-0 \
       libatk1.0-0 libatk-bridge2.0-0 libatspi2.0-0 libcups2 libdrm2 libgbm1 \
       libx11-6 libx11-xcb1 libxcomposite1 libxdamage1 libxext6 libxfixes3 libxrandr2 \
       libxcb1 libxkbcommon0 libxshmfence1 libpango-1.0-0 libcairo2 libasound2 \
       fonts-wqy-microhei \
    && node /app/node_modules/playwright-core/cli.js install chromium --only-shell \
    && SHELL_BIN="$(find /app/ms-playwright -maxdepth 3 -type f \( -name 'chrome-headless-shell' -o -name 'headless_shell' \) | head -n 1)" \
    && test -n "$SHELL_BIN" \
    && echo "Playwright headless shell: $SHELL_BIN" \
    && node -e "const pw = require('/app/node_modules/playwright-core'); if (!pw.chromium) process.exit(1);" \
    && if ldd "$SHELL_BIN" | grep -F 'not found'; then exit 1; fi \
    && find /app/ms-playwright -type d -name locales -exec find {} -type f -name '*.pak' ! -name 'en-US.pak' ! -name 'zh-CN.pak' -delete \; \
    && rm -rf /var/lib/apt/lists/* /var/cache/apt/* /usr/share/doc/* /usr/share/man/* /usr/share/info/* /usr/share/locale/* /tmp/*

FROM captcha-${CAPTCHA_RUNTIME} AS runtime-0

FROM captcha-${CAPTCHA_RUNTIME} AS runtime-1
COPY --from=mihomo-runtime /mihomo /usr/local/bin/mihomo

FROM runtime-${PROXY_RUNTIME} AS runtime
