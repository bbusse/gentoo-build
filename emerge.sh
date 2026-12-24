#!/usr/bin/env bash

set -eo pipefail

# Remove the binpkgs no installed package came from, the seed's leftovers,
# so the stage4 tarball holds what this build installed and nothing older
prune_binpkgs() {
    find "${PKGDIR}" -name '*.gpkg.tar' | awk -F/ '
    {
        f = $NF
        sub(/\.gpkg\.tar$/, "", f)
        id = f
        sub(/.*-/, "", id)
        sub(/-[0-9]+$/, "", f)
        v = "/var/db/pkg/" $(NF - 2) "/" f "/BUILD_ID"
        b = ""
        if ((getline b < v) <= 0 || b != id)
            print
        close(v)
    }' | xargs -r rm -f
    emaint binhost --fix
}

main() {
    local target_flavour
    target_flavour="${1}"

    # Parallelization knobs (override via env): EMERGE_JOBS/EMERGE_LOAD and MAKEOPTS
    local emerge_jobs
    emerge_jobs="${EMERGE_JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 2)}"
    local emerge_load
    emerge_load="${EMERGE_LOAD:-${emerge_jobs}}"
    # Respect existing MAKEOPTS, else set a sane default
    export MAKEOPTS="${MAKEOPTS:--j${emerge_jobs}}"

    printf "Building gentoo flavour: %s\n" "${target_flavour}"

    # Cortex-A53 errata linker workarounds for every arm64 flavour. Not in
    # make.conf, that is shared with amd64 whose ld rejects the options.
    # See gentoo-config/env/cortex-a53-errata
    case "$(uname -m)" in
    aarch64 | arm64)
        mkdir -p /etc/portage/package.env
        cp /etc/portage/package.env.arm64 /etc/portage/package.env/cortex-a53-errata
        # graphene with NEON, see gentoo-config/profile.arm64
        mkdir -p /etc/portage/profile
        cp -r /etc/portage/profile.arm64/. /etc/portage/profile/
        ;;
    riscv64)
        # One LLVM for all packages, see gentoo-config/profile.riscv64
        mkdir -p /etc/portage/profile
        cp -r /etc/portage/profile.riscv64/. /etc/portage/profile/
        ;;
    esac

    # Portage writes its binpkgs to a cache mount, see the Containerfile. They
    # outlive a failed build and the next one of this flavour installs them
    export PKGDIR
    PKGDIR="/var/cache/binpkgs-cache/${target_flavour}-$(uname -m)"
    mkdir -p "${PKGDIR}"

    # Without any, start from the binpkgs of the last published stage4 of this
    # flavour, mounted by image-builder. --usepkg installs those whose USE and
    # deps still match
    if [ ! -f "${PKGDIR}/Packages" ] && [ -f /var/cache/binpkgs-seed/Packages ]; then
        cp -a /var/cache/binpkgs-seed/. "${PKGDIR}/"
    fi
    # emerge trusts the index and fails on a listed binpkg that is gone, the
    # host cleans up files in the cache that were not used for long
    emaint binhost --fix

    # --newuse --update reconciles USE differences against what the stage3
    # already has installed instead of erroring out on a slot conflict. rust
    # wants net-misc/curl[http2] while the stage3 ships curl without it, which
    # otherwise stops the sway flavours dead. image-builder's chroot merge
    # carries the same flags for the same reason

    # vim generates its Wayland protocols with wayland-scanner, its ebuild
    # does not depend on it
    emerge -qv --oneshot --noreplace dev-util/wayland-scanner

    # The ebuilds of k3s (@containers) and refind-bin (@essentials) install
    # upstream's prebuilt binaries. Upstream builds none for riscv64
    local exclude
    exclude=""
    case "$(uname -m)" in
    riscv64)
        exclude="--exclude sys-cluster/k3s --exclude sys-boot/refind-bin"
        ;;
    esac

    # --keep-going builds what does not depend on a failed package, so one run
    # reports every failure and caches the rest. emerge still fails at the end
    # shellcheck disable=SC2086
    case "${target_flavour}" in
    containeros)
        emerge -qv ${exclude} \
            --jobs "${emerge_jobs}" \
            --load-average "${emerge_load}" \
            --newuse --update \
            --usepkg \
            --keep-going \
            --buildpkg \
            --buildpkg-exclude \
            "virtual/* \
               sys-kernel/*-sources" \
            @containers \
            @essentials \
            @net
        ;;
    k8s)
        emerge -qv ${exclude} \
            --jobs "${emerge_jobs}" \
            --load-average "${emerge_load}" \
            --newuse --update \
            --usepkg \
            --keep-going \
            --buildpkg \
            --buildpkg-exclude \
            "virtual/* \
               sys-kernel/*-sources" \
            @k8s \
            @essentials \
            @net
        ;;
    sway)
        # Real hardware, unlike sway-virt: build mesa with the Gallium
        # driver each supported SoC needs. One rootfs serves every board of
        # an arch (gentoo-sway-pine64 reuses this rootfs and only swaps the
        # kernel), so the arm64 file carries lima and panfrost together
        # while amd64 gets the Intel driver
        case "$(uname -m)" in
        aarch64 | arm64)
            cp /etc/portage/package.use.hwaccel /etc/portage/package.use/
            ;;
        x86_64 | amd64)
            cp /etc/portage/package.use.hwaccel-amd64 /etc/portage/package.use/
            ;;
        *)
            printf 'No hwaccel USE flags for %s, mesa will be swrast-only\n' \
                "$(uname -m)" >&2
            ;;
        esac

        emerge -qv ${exclude} \
            --jobs "${emerge_jobs}" \
            --load-average "${emerge_load}" \
            --newuse --update \
            --usepkg \
            --keep-going \
            --buildpkg \
            --buildpkg-exclude \
            "virtual/* \
               sys-kernel/*-sources" \
            @dev \
            @dev-lang \
            @sway \
            @essentials \
            @virt \
            @net
        ;;
    sway-virt)
        emerge -qv ${exclude} \
            --jobs "${emerge_jobs}" \
            --load-average "${emerge_load}" \
            --newuse --update \
            --usepkg \
            --keep-going \
            --buildpkg \
            --buildpkg-exclude \
            "virtual/* \
               sys-kernel/*-sources" \
            @dev \
            @dev-lang \
            @sway-virt \
            @essentials \
            @virt \
            @net
        ;;
    *)
        printf "Unknown gentoo flavour: %s\n" "${target_flavour}" >&2
        exit 1
        ;;
    esac

    prune_binpkgs

    # The cache mount is not part of the image
    mkdir -p /var/cache/binpkgs
    cp -a "${PKGDIR}/." /var/cache/binpkgs/
}

main "$@"
