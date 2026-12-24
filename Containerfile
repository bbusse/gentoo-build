ARG TARGET_ARCH
# The stage3 build-stage3 pushed for TARGET_ARCH, an image holding nothing
# but /stage3.tar.xz. Set it for a stage3 in another registry
ARG STAGE3_IMAGE=ghcr.io/bbusse/gentoo-stage3-${TARGET_ARCH}:latest

FROM docker.io/gentoo/portage:latest as portage
FROM ${STAGE3_IMAGE} AS stage3

# GNU tar, busybox's drops the xattrs file capabilities live in
FROM alpine AS stage3-root
RUN apk add --no-cache tar xz
COPY --from=stage3 /stage3.tar.xz /stage3.tar.xz
# Device nodes can only be created by root, containers get their own /dev
RUN mkdir /stage3root && \
    tar -xpf /stage3.tar.xz --exclude='./dev/*' --xattrs-include='*.*' \
        --numeric-owner -C /stage3root

FROM scratch
COPY --from=stage3-root /stage3root/ /
ARG TARGET_ARCH
ARG TARGET_FLAVOUR
LABEL maintainer="Björn Busse <bj.rn@baerlin.eu>"
LABEL org.opencontainers.image.source=https://github.com/bbusse/gentoo-build

# Copy portage volume
COPY --from=portage /var/db/repos/gentoo /var/db/repos/gentoo

RUN mkdir -p /etc/portage/package.use && \
    mkdir -p /etc/portage/package.unmask /etc/portage/package.mask \
        /etc/portage/package.accept_keywords /etc/portage/env

COPY emerge.sh /usr/local/bin

# Fetch portage config from the separate gentoo-config repo
ARG GENTOO_CONFIG_REF=main
RUN curl -L "https://github.com/bbusse/gentoo-config/archive/refs/heads/${GENTOO_CONFIG_REF}.tar.gz" | \
        tar -xzf - -C /tmp && \
    mv /tmp/gentoo-config-${GENTOO_CONFIG_REF} /tmp/gentoo-config && \
    cp /tmp/gentoo-config/make.conf /etc/portage/ && \
    cp /tmp/gentoo-config/package.use /etc/portage/package.use/ && \
    cp /tmp/gentoo-config/package.use.hwaccel /etc/portage/ && \
    cp /tmp/gentoo-config/package.use.hwaccel-amd64 /etc/portage/ && \
    cp -r /tmp/gentoo-config/env/. /etc/portage/env/ && \
    cp /tmp/gentoo-config/package.env.arm64 /etc/portage/ && \
    cp -r /tmp/gentoo-config/profile.arm64 /etc/portage/ && \
    cp -r /tmp/gentoo-config/profile.riscv64 /etc/portage/ && \
    cp /tmp/gentoo-config/package.unmask/* /etc/portage/package.unmask/ && \
    cp /tmp/gentoo-config/package.mask/* /etc/portage/package.mask/ && \
    cp /tmp/gentoo-config/package.accept_keywords /etc/portage/package.accept_keywords/ && \
    cp -r /tmp/gentoo-config/sets /etc/portage/sets && \
    rm -rf /tmp/gentoo-config

# Register any overlays needed by the sets above (e.g. x11-misc/vju for
# @sway lives in bbusse-overlay, not the main tree) - space separated
# repo URLs. git isn't installed at this point in the base image, so
# fetch a tarball of the default branch the same way gentoo-config is
# fetched above, rather than git clone. The repos.conf section name
# must match the repo's own profiles/repo_name (Portage silently
# ignores the repo otherwise), which doesn't necessarily match the
# URL's basename - read it from the fetched tree instead of guessing
ARG GENTOO_OVERLAYS=""
RUN mkdir -p /etc/portage/repos.conf && \
    for url in ${GENTOO_OVERLAYS}; do \
        url_name="$(basename "${url%.git}")" && \
        curl -L "${url}/archive/refs/heads/main.tar.gz" | tar -xzf - -C /tmp && \
        name="$(cat /tmp/"${url_name}"-main/profiles/repo_name)" && \
        mv /tmp/"${url_name}"-main /var/db/repos/"${name}" && \
        printf '[%s]\nlocation = /var/db/repos/%s\nsync-type = git\nsync-uri = %s\nauto-sync = yes\n' \
            "${name}" "${name}" "${url}" > /etc/portage/repos.conf/"${name}".conf; \
    done

# Build. The cache mount keeps the binpkgs of a failed build on the host for
# the next one
RUN --mount=type=cache,id=gentoo-stage4-binpkgs,target=/var/cache/binpkgs-cache \
    target_arch="${TARGET_ARCH}" && \
    unset TARGET_ARCH && \
    rm -rf /.git || printf "No .git in /\n" && \
    rm -rf /var/.git || printf "No .git in /var\n" && \
    rm -rf /var/tmp/.git || printf "No .git in /var/tmp\n" && \
    emerge.sh "${TARGET_FLAVOUR}" && \
    mkdir -p /etc/gentoo-build && \
    stamp="$(date -u -d "$(cat /var/db/repos/gentoo/metadata/timestamp.chk)" +%s)" && \
    date -u -d "@$((stamp - 86400))" +%Y%m%d > /etc/gentoo-build/portage-snapshot && \
    printf '%s\n' "${GENTOO_OVERLAYS}" > /etc/gentoo-build/overlays && \
    tar -cJf /gentoo-stage4-${TARGET_FLAVOUR}-${target_arch}.tar.xz /var/cache/binpkgs \
        /etc/gentoo-build/portage-snapshot /etc/gentoo-build/overlays && \
    sha384sum /gentoo-stage4-${TARGET_FLAVOUR}-${target_arch}.tar.xz > /gentoo-stage4-${TARGET_FLAVOUR}-${target_arch}.tar.xz.sha384 && \
    cp /gentoo-stage4-${TARGET_FLAVOUR}-${target_arch}.tar.xz /output && \
    cp /gentoo-stage4-${TARGET_FLAVOUR}-${target_arch}.tar.xz.sha384 /output
