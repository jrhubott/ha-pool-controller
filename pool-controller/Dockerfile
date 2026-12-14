# BUILD_FROM must be declared globally (before any FROM) to be injectable
# by the HA Supervisor build system
ARG BUILD_FROM
# Clone the controller repo at a pinned version (tag like v8.4.0 or branch like main)
ARG NJSPC_REF=v8.4.0
# Use the latesrt version of the dashpanel as it doesn't have meaninfull tags
ARG DASHPANEL_TAG=latest
# ser2net and its gensio library, built from source for the optional RS-485
# mirror: timeout-on-os-queue needs ser2net 4.6.10 with gensio 3.x, newer than
# Debian trixie ships (4.6.4 / 2.8.13)
ARG GENSIO_REF=v3.0.5
ARG SER2NET_REF=v4.6.10
# =============================================================================
# Stage 0: Build gensio and ser2net from source (used by the mirror option)
# Built on the same base as the final image so the libraries match.
# =============================================================================
FROM ${BUILD_FROM} AS ser2net-build

ARG GENSIO_REF
ARG SER2NET_REF

RUN apt-get update && apt-get install -y --no-install-recommends \
    autoconf \
    automake \
    build-essential \
    ca-certificates \
    git \
    libssl-dev \
    libtool \
    libyaml-dev \
    pkg-config \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build

# Only what ser2net needs: no language bindings, no IPMI, sound or mDNS
# backends. OpenSSL stays so the mirror could use TLS later.
RUN git clone --depth 1 --branch "${GENSIO_REF}" \
        https://github.com/cminyard/gensio.git gensio \
    && cd gensio \
    && ./reconf \
    && ./configure --prefix=/usr/local \
        --without-python --without-go --without-swig --without-tcl \
        --without-glib --without-openipmi --without-alsa --without-portaudio \
        --without-avahi --without-sctp --without-udev --without-cplusplus \
        --without-tcp-wrappers --disable-doc \
    && make -j"$(nproc)" \
    && make install \
    && make install DESTDIR=/out \
    && ldconfig

RUN git clone --depth 1 --branch "${SER2NET_REF}" \
        https://github.com/cminyard/ser2net.git ser2net \
    && cd ser2net \
    && ./reconf \
    && ./configure --prefix=/usr/local --sysconfdir=/etc \
    && make -j"$(nproc)" \
    && make install DESTDIR=/out \
    && rm -rf /out/usr/local/include /out/usr/local/share /out/usr/local/bin \
        /out/usr/local/lib/pkgconfig /out/usr/local/lib/*.a /out/usr/local/lib/*.la
# =============================================================================
# Stage 1: Build nodejs-poolController from source
# =============================================================================
FROM node:20-bookworm-slim AS controller-build

ARG NJSPC_REF

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    git \
    python3 \
    make \
    g++ \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build


RUN git clone --depth 1 --branch "${NJSPC_REF}" \
    https://github.com/tagyoureit/nodejs-poolController.git .

# Apply any patches from the patches/ directory
COPY patches/ /tmp/patches/
RUN set -e; \
    patches=$(find /tmp/patches -maxdepth 1 -name '*.patch' | sort); \
    if [ -n "${patches}" ]; then \
      echo "Verifying patches apply cleanly..." && \
      echo "${patches}" | xargs git apply --check && \
      echo "Applying patches..." && \
      echo "${patches}" | xargs git apply && \
      echo "All patches applied successfully."; \
    else \
      echo "No patches to apply."; \
    fi

# Install all dependencies, build TypeScript, then prune dev deps
RUN npm ci && npm run build && npm prune --production

# =============================================================================
# Stage 2: Reference dashPanel pre-built image (used only as a COPY source)
# =============================================================================
FROM ghcr.io/rstrouse/njspc-dash:${DASHPANEL_TAG} AS dashpanel

# =============================================================================
# Stage 3: Final Home Assistant add-on image
# =============================================================================
FROM ${BUILD_FROM}

# Install Node.js 20 from NodeSource and runtime dependencies.
# curl must be kept — bashio uses it to call the HA Supervisor API.
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    ca-certificates \
    jq \
    libssl3t64 \
    libyaml-0-2 \
    && curl -fsSL https://deb.nodesource.com/setup_20.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && apt-get autoremove -y \
    && rm -rf /var/lib/apt/lists/*

# ser2net and gensio (Stage 0), for the optional RS-485 mirror
COPY --from=ser2net-build /out/usr/local /usr/local
RUN ldconfig && ser2net -v

# Copy built controller from Stage 1
COPY --from=controller-build /build/dist /app/njspc/dist
COPY --from=controller-build /build/node_modules /app/njspc/node_modules
COPY --from=controller-build /build/package.json /app/njspc/package.json
COPY --from=controller-build /build/defaultConfig.json /app/njspc/defaultConfig.json
COPY --from=controller-build /build/web /app/njspc/web

# Copy dashPanel from Stage 2
COPY --from=dashpanel /app /app/dashpanel

# Create app-level directories (not /data — HA mounts that as a volume at runtime)
RUN mkdir -p \
    /app/njspc/logs \
    /app/njspc/backups \
    /app/dashpanel/logs \
    /app/dashpanel/backups

# Copy s6-overlay service definitions and init scripts
COPY rootfs /
